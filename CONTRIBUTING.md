# 开发与贡献

[中文 README](README.md) · [English README](README.en.md)

## 构建与验证

运行系统要求 macOS 13+；构建仍需要带 macOS 26 SDK 的 Xcode / Swift，以编译带可用性保护的 Liquid Glass 界面。以下命令均在项目根目录运行。

```sh
KEYPIN_ARCH=universal ./scripts/ci.sh
```

`ci.sh` 与 GitHub CI 使用相同的测试、本地化、发布脚本检查和开发包构建流程。Universal 模式先执行本机架构测试，再用 x86_64 XCTest 驱动执行 Intel 测试，最后校验主程序、焦点辅助程序及嵌入代码均包含两个架构。Apple silicon 本机需要先安装 Rosetta；Actions 会显式安装。省略 `KEYPIN_ARCH` 时只构建本机架构，也可设置为 `arm64` 或 `x86_64`。SwiftPM 依赖通过 `Package.resolved` 固定；公开依赖下载禁用 Keychain/netrc 凭据读取。

当前应用输出到 `build/KeyPin.app`。打包先构建、嵌入 Sparkle、签名并校验，再替换当前应用；成功后清除暂存包。打包失败会恢复当前应用，不修改用户命令或登录项。请勿并发运行打包脚本。本地默认签名为 ad-hoc，未做 Developer ID 签名或公证；正式 GitHub Actions 发布流程见[发布指南](docs/releasing.md)。

代码在 [mreasonyang/keypin](https://github.com/mreasonyang/keypin) 的 `main` 分支管理。提交 PR 前运行上述检查；请勿提交构建产物、用户配置、证书或私钥。普通 CI 不读取发布凭据，正式发布只从明确的版本标签构建。

## 隔离预览

```sh
./scripts/preview.sh active zh-Hans light
./scripts/preview.sh paused en dark compact
./scripts/preview.sh secure zh-Hans light compact
./scripts/preview.sh switching en dark
./scripts/preview.sh waiting zh-Hans light
./scripts/preview.sh error en light
./scripts/preview.sh long-error en light short
./scripts/preview.sh long-error zh-Hans light short --expanded
./scripts/preview.sh settings en dark --expanded
./scripts/preview.sh many en light popover
./scripts/preview.sh about zh-Hans light
./scripts/preview.sh about-update-ready zh-Hans light
./scripts/preview.sh about-update-available en dark
./scripts/preview.sh about-update-failure ja light
./scripts/preview.sh first ja light
./scripts/preview.sh first-confirm ja light
./scripts/preview.sh settings ko reduced
./scripts/preview.sh many-200 en light
./scripts/preview.sh first-source-gone en light
./scripts/preview.sh first-save-retry en light
./scripts/preview.sh delayed-switch en light
./scripts/preview.sh skipped zh-Hans light
./scripts/preview.sh paused-missing zh-Hant dark
./scripts/preview.sh duplicates en light
./scripts/preview.sh many-last en dark
./scripts/preview.sh active zh-Hans dark popover contrast
./scripts/preview.sh single ja light popover --query=no-match
./scripts/preview.sh many zh-Hans light --query=ABC
./scripts/preview.sh many en dark --query=no-match
./scripts/preview.sh active zh-Hans light --snapshot=/tmp/keypin-panel.png
```

搜索预览可用 `--query=关键词` 指定初始查询。`--snapshot=绝对路径.png` 将当前预览的内容视图保存到指定位置后退出，父目录需要已存在。只渲染预览应用自己的内容，系统窗口边框和弹出层背后的桌面不包含在内。批量渲染可同时指定 `--smoke-test`，预览窗口在后台绘制，开关等系统控件会使用非活动配色。两种模式都会校验高度上限，主面板和引导还会检查顶部与底部是否绘制了可见控件。

检查交互时，先在 `many-last` 确认末尾的已选行可见。用 ⌘F 搜索名称和 ID，检查一个结果或没有结果时面板高度稳定，↑ ↓ 只移动高亮，回车才确认。回到主面板后用 ⇧⌘P 或按住 ⌥ 点按菜单栏图标，验证暂停保留当前输入法，恢复时切回上次选择。再用 `first` 检查「使用当前输入法」只进入确认页，关闭立即保持后只保存目标。

界面检查在当前 macOS 图形会话中渲染五种语言的原生窗口与菜单栏弹窗。覆盖浅色和深色、增强对比度、降低透明度、短屏幕、展开的帮助与错误、单项和长列表。检查窗口宽高、过滤前后的尺寸、关键控件在面板内的位置。截图、尺寸和操作记录默认保存在 `build/panel-review/`。

```sh
./scripts/preview.sh --build-only
python3 scripts/test-panel.py --accessibility
python3 scripts/test-ui-flows.py
```

`test-ui-flows.py` 在两种外观、两种容器和五种语言下分别走完 14 条操作路径。它通过预览自身的辅助功能接口按下按钮和开关，向原生搜索框写入测试文本并发出编辑通知，调用当前窗口的 `performKeyEquivalent(with:)` 检查快捷键。每一步校验界面或内存服务状态。脚本不向系统发送按键，不需要全局辅助功能授权。可单独运行 `./scripts/preview.sh keys zh-Hans dark popover --walkthrough` 或 `./scripts/preview.sh first-refresh en light --walkthrough` 复查对应流程。

调试预览使用内存服务，不访问用户配置、不切换输入法、不注册登录项。预览包使用独立身份，release 不含预览入口。状态还包括 `missing`、`empty`、`failure`、`first-many`、`first-save-error`、`first-login-error`。`first-confirm` 直接进入引导确认页，`long-error` 提供长错误提示和长列表。关于页预览不连接更新源。

边界预览包括 `first-empty`、`first-refresh`（刷新后出现输入法）、`first-source-gone`（确认前移除，返回刷新可恢复）、`first-save-retry` / `save-retry`（首次保存失败后重试）、`config-error`、`settings-config-error`、`settings-login-error`、`settings-busy-completes`、`retry-success`、`long-name`、`first-long-name`、`many-200` 与 `delayed-switch`。延迟切换与登录忙碌预览在启动对应操作后约 15 秒完成，便于测试中途停用与恢复；这些场景不模拟真实系统故障。

第四个参数起可以组合外观和布局选项。`compact` 在预览窗口中使用弹出面板布局，`popover` 打开真实菜单栏弹出面板，`short` 将高度上限设为 420 pt。`contrast` 为当前预览设置高对比度外观，第三个参数使用 `reduced` 可预览降低透明度的样式。两者均不修改系统偏好。

本地化检查同时拒绝缺失键和未引用键。

在预览命令末尾添加 `legacy` 可检查旧系统使用的材质和按钮；`--smoke-test` 会在完成窗口渲染后退出。GitHub CI 还把 macOS 26 构建的同一份 Universal 包放到 macOS 15 的 arm64 与 x86_64 runner 上运行 CLI、辅助程序入口及五语言明暗界面。macOS 13/14 仍需实际系统验收。

打包校验读取每个 Mach-O 架构的最低系统版本，拒绝主程序、辅助程序或 Sparkle 组件高于应用声明的系统要求。源码测试、打包验证、已安装应用和真实跨 App 输入验收不能互相替代。

使用 `--accessibility` 时，预览只读取自己窗口里提供给 macOS 辅助功能的控件，检查本地化名称、角色、开关值和禁用状态。`accessibility.json` 记录各场景带标识的控件数量。该检查无法判断 VoiceOver 实际朗读的顺序与发音。批量脚本还会通过内存服务触发保存失败、目标移除、重试和恢复，结果截图带有 `exercise` 或 `recover` 后缀。

## 打包应用的隔离验收

在有图形会话的 Mac 上先运行 `./scripts/package.sh` 生成未配置生产更新源的开发包，再运行以下命令。第二条适用于已经有支持 JSON 命令行的旧版应用时。

```sh
python3 scripts/test-app-e2e.py
python3 scripts/test-app-e2e.py --previous "/path/to/previous/KeyPin.app" --launchd
```

脚本先用随机输入法 ID 检查每个可执行文件能否读到独立的临时用户目录。通过后再验证命令行并发修改、后台进程启动与重启、配置损坏和修复、登录项归属迁移、命令链接、辅助程序退出码。提供 `--previous` 时，旧包在临时目录写入配置，随后由开发包原位替换。脚本不调用 `install` 或 `uninstall`，也不会要求用户注销。

`--launchd` 通过随机名称的临时任务启动开发包，检查进程和锁后卸载该任务。仅当本机已有安全输入时可额外使用 `--secure-apply`，验证应用拒绝对当前输入法执行一次切换。脚本不会自行开启或关闭系统安全输入。真实跨应用切换、注销后启动和从生产源安装更新需要另行验收。

## 文档维护

- `README.md` 默认使用中文，`README.en.md` 为英文；保持章节、表格和链接对应，并在顶部提供语言切换。
- 使用方法放在 README；详细界面约定放在 [行为参考](docs/behavior.md)，命令参数与 JSON 协议放在 [CLI 参考](docs/cli.md)。
- 修改文档后检查相对链接、命令示例和两种语言的一致性；只有行为改变时才更新对应测试与验收记录。
