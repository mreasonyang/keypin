# 开发与贡献

[中文 README](README.md) · [English README](README.en.md)

## 构建与验证

运行系统要求 macOS 13+；构建仍需要带 macOS 26 SDK 的 Xcode / Swift，以编译带可用性保护的 Liquid Glass 界面。以下命令均在项目根目录运行。

```sh
KEYPIN_ARCH=universal ./scripts/ci.sh
```

`ci.sh` 与 GitHub CI 使用相同的测试、本地化、发布脚本检查和开发包构建流程。Universal 模式先执行本机架构测试，再用 x86_64 XCTest 驱动执行 Intel 测试，最后校验主程序、焦点辅助程序及嵌入代码均包含两个架构。Apple silicon 本机需要先安装 Rosetta；Actions 会显式安装。省略 `KEYPIN_ARCH` 时只构建本机架构，也可设置为 `arm64` 或 `x86_64`。SwiftPM 依赖通过 `Package.resolved` 固定；公开依赖下载禁用 Keychain/netrc 凭据读取。

当前应用输出到 `build/KeyPin.app`。打包先构建、嵌入 Sparkle、签名并校验，再替换当前应用；成功后清除暂存包。打包失败会恢复当前应用，不修改用户命令或登录项。请勿并发运行打包脚本。本地默认签名为 ad-hoc，未做 Developer ID 签名或公证；正式 GitHub Actions 发布流程见[发布指南](docs/releasing.md)。

焦点辅助程序由 `scripts/embed-focus-helper.sh` 单独编译。正式功能只需要输入法目录、配置和焦点请求检查。预览的辅助程序只会返回用法错误。打包时仅对暂存包中的 release 主程序执行 `strip -S -x`，SwiftPM 的原始程序和对应的 dSYM 可留作符号化。构建脚本会核对架构、最低系统要求、嵌套签名和辅助程序依赖。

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
./scripts/preview.sh many-200 en dark popover short --walkthrough
./scripts/preview.sh first-source-gone en light
./scripts/preview.sh first-save-retry en light
./scripts/preview.sh delayed-switch en light
./scripts/preview.sh skipped zh-Hans light
./scripts/preview.sh paused-missing zh-Hant dark
./scripts/preview.sh duplicates en light
./scripts/preview.sh many-last en dark
./scripts/preview.sh active zh-Hans dark popover contrast
./scripts/preview.sh single ja light popover --query=no-match
./scripts/preview.sh artwork en dark popover
./scripts/preview.sh first-artwork zh-Hans light
./scripts/preview.sh settings-logs zh-Hans light popover --exercise
./scripts/preview.sh settings-logs en dark popover short --expanded --walkthrough
./scripts/preview.sh many zh-Hans light --query=demo.abc
./scripts/preview.sh many zh-Hans light --query=ABC
./scripts/preview.sh many en dark --query=no-match
./scripts/preview.sh active zh-Hans light --snapshot=/tmp/keypin-panel.png
```

搜索预览可用 `--query=关键词` 指定初始查询。`--snapshot=绝对路径.png` 将当前预览的内容视图保存到指定位置后退出，父目录需要已存在。只渲染预览应用自己的内容，系统窗口边框和弹出层背后的桌面不包含在内。批量渲染可同时指定 `--smoke-test`，预览窗口在后台绘制，开关等系统控件会使用非活动配色。两种模式都会校验高度上限，主面板和引导还会检查顶部与底部是否绘制了可见控件。

检查交互时，先在 `many-last` 确认末尾的已选行可见。用 ⌘F 搜索名称和 ID，检查一个结果或没有结果时面板高度稳定，↑ ↓ 只移动高亮，回车才确认。回到主面板后用 ⇧⌘P 或按住 ⌥ 点按菜单栏图标，验证暂停保留当前输入法，恢复时切回上次选择。再用 `first` 检查「使用当前输入法」只进入确认页，关闭立即保持后只保存目标。

界面检查在当前 macOS 图形会话中渲染五种语言的原生窗口与菜单栏弹窗。覆盖浅色和深色、增强对比度、降低透明度、短屏幕、展开的帮助与错误、单项和长列表。检查窗口宽高、过滤前后的尺寸、关键控件在面板内的位置。截图、尺寸和操作记录默认保存在 `build/panel-review/`。

```sh
./scripts/preview.sh --build-only
python3 scripts/test-panel.py --quick --accessibility --output build/panel-quick
python3 scripts/test-panel.py --accessibility
python3 scripts/test-panel-alignment.py
python3 scripts/test-ui-flows.py
```

对齐测试在五种语言、两种外观和两种容器下分别绘制九种状态。逐项检查搜索、设置、状态说明、开关、两行输入法和两个底部操作的位置。常规状态间对照整个列表。出现异常提示时，比较顶部位置和底部相对边距。允许 1 pt 的取整差异。结果与截图保存在 `build/panel-alignment/`。

控件测试覆盖 19 条操作路径、2 种外观、2 种容器和 5 种语言，共 380 组。脚本通过预览自身的辅助功能接口按下按钮和开关，向原生搜索框写入测试文本并发出编辑通知。窗口快捷键通过 `performKeyEquivalent(with:)` 验证，编辑期间的方向键、回车与 Esc 通过原生编辑器代理验证。每组都会核对界面和内存服务状态。脚本不向系统发送按键，也不需要全局辅助功能授权。

可单独运行 `./scripts/preview.sh keys zh-Hans dark popover --walkthrough`，将 `keys` 换成其他场景名即可复查对应流程。

| 场景 | 检查内容 |
| --- | --- |
| `many-200` | 从单条结果返回长列表，检查连续下移和上移后高亮行完整可见，回车只应用选中项。再次搜索后按 Esc 返回已选行。 |
| `language` | 切换语言后，同步界面和菜单，保留搜索词与结果。 |
| `lifecycle`、`first-lifecycle` | 关闭后释放旧视图，重开后清空搜索，保留未完成的引导草稿。 |
| `settings-logs` | 在 420 pt 限高下展开帮助，打开日志目录失败后，错误提示和重试入口都应可见。 |

运行 `./scripts/preview.sh lifecycle zh-Hans light --walkthrough --cycles=100` 可在同一进程连续关闭和重开面板。脚本逐次验证旧视图和弹窗实例释放与搜索清空，在首轮、每 10 轮和末轮输出进程物理内存占用（字节）。在 `light` 后添加 `popover` 可以复测菜单栏弹窗。连续重开最多可指定 5,000 轮。另加 `--heap-stats` 可按相同间隔读取进程内的在用堆字节数、在用块数、已分配堆字节数和窗口数量。采集这些信息本身可能改变内存占用，请单独运行。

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

脚本先用随机输入法 ID 检查每个可执行文件能否读到独立的临时用户目录。通过后再验证命令行并发修改、后台进程启动与重启、配置损坏和修复、登录项归属迁移、命令链接、辅助程序退出码、配置文件权限、未知字段保留、重复保存不改写文件和超出 64 KiB 限制时保留原始内容。提供 `--previous` 时，旧包在临时目录写入配置，随后由开发包原位替换。脚本不调用 `install` 或 `uninstall`，也不会要求用户注销。

`--toggle-batches 20` 可将并发验收增加到 20 轮，每轮同时启动 6 个 CLI 进程，逐轮核对操作回复和文件内容。脚本还会在临时目录里模拟 GUI 实例标记不可读，检查 `toggle` 报错时保留原配置。并发命令退出异常时，报告只展示批次、命令名、退出状态和已知错误码。

`--launchd` 通过随机名称的临时任务启动开发包，检查进程和锁后卸载该任务。仅当本机已有安全输入时可额外使用 `--secure-apply`，验证应用拒绝对当前输入法执行一次切换。脚本不会自行开启或关闭系统安全输入。真实跨应用切换、注销后启动和从生产源安装更新需要另行验收。

## 本机性能复测

使用同一台 Mac、同一套工具链和相同架构。先构建候选版的开发包和隔离预览。将参照版本的源码导出到独立目录，将它的两个同名应用包也放在该目录下。下列示例假设目录为 `build/reference`，含 `Sources`、`packaging`、`KeyPin.app` 和 `KeyPin Preview.app`。

```sh
python3 scripts/measure-core.py --baseline build/reference --rounds 6
python3 scripts/measure-interaction.py --baseline build/reference --rounds 4 --repeats 3
python3 scripts/measure-app.py --baseline build/reference --candidate build --seconds 70 --rounds 4 --repeats 5
```

三个脚本都支持省略 `--baseline`，单独测量当前版本。采样期内请避免同时构建或运行界面测试。短时测量会受系统负载影响。输出保存在 `build/performance/`。

- `core.json` 保存核心步骤的 CPU 用时和实际耗时。两个版本使用相同的优化编译测试入口，交替执行并核对工作量校验值。
- `interaction.json` 保存原生搜索框编辑、列表下移、两项和 200 项窗口呈现的 CPU 用时。脚本确认下移 72 次后回车只应用一次，检查新版本的 14 处目标位置，记录参照版本的裁切情况。可加 `--snapshots build/performance/controls` 在计时结束后另起进程，保存各检查位置的窗口内容。
- `app.json` 保存开发包的后台占用、CLI 和辅助程序开销。使用临时用户目录，暂停保持或指定一个不存在的目标。辅助程序只接收过期请求。预览渲染用时包含进程启动和截图。驻留开销来自预热后采样窗口的首尾两次进程读数。

查阅[界面与性能验收](docs/UI-PERFORMANCE-ACCEPTANCE-20261213.md)了解采样口径、原生控件覆盖和实机限制。

## 文档维护

- `README.md` 默认使用中文，`README.en.md` 为英文；保持章节、表格和链接对应，并在顶部提供语言切换。
- 使用方法放在 README；详细界面约定放在 [行为参考](docs/behavior.md)，命令参数与 JSON 协议放在 [CLI 参考](docs/cli.md)。
- 修改文档后检查相对链接、命令示例和两种语言的一致性；只有行为改变时才更新对应测试与验收记录。
