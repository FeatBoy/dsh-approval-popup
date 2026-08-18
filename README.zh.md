# @featboy/dsh-approval-popup

> **⚠️ 非 DeepSeek 官方项目。** 这是为
> [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) Web
> 界面（`dsh web`）开发的独立社区插件，与 DeepSeek 无任何隶属或背书关系。

为 **DeepSeek Harness** 提供宿主端插件：把**任意会话**的授权请求以原生
**Windows** 通知式小窗呈现（会话标题、工具名、授权原因、授权/拒绝按钮），
不再需要逐一会话翻找被埋没的授权请求。

![仅限 Windows](https://img.shields.io/badge/platform-Windows-blue) ![DSH 0.1.0-rc.6](https://img.shields.io/badge/DSH-0.1.0--rc.6-purple) ![MIT](https://img.shields.io/badge/license-MIT-green)

## 功能

- **全局通知**：任何会话的授权请求都在主屏右下角弹出小窗，**不抢占键盘焦点**，
  正在编码/聊天完全不受打断。
- **圆角深色卡片、琥珀色点缀**：近黑底 + 琥珀描边 + 圆角卡片/按钮 + 阴影，
  与 DSH Web UI 授权样式一致。
- **滑动动画**：从右侧滑入（500ms 缓出）、决定后向右滑出（350ms 缓入）。
- **注意力闪烁**：出现后约 3 秒内边框、外圈辉光与整卡遮罩同步脉动，一眼可见
  又不打扰。
- **多请求堆叠**：并发请求自右下角向上堆叠（跨进程槽位文件 + 文件锁，死进程
  自动清理）。
- **Web UI 同步消失**：在网页里处理授权后，弹窗约 1 秒内自动播放退场动画消失。
- **失效安全**：请求已被其他渠道处理后点击弹窗按钮 → 静默退场（不再误报
  “无法连接”）。
- **全参数可配置**：几何、配色、动画时长、轮询间隔、堆叠数均可通过插件
  config 定制。

## 环境要求

| 项目 | 要求 |
|---|---|
| 操作系统 | **仅 Windows**（`os: ["win32"]`；其他平台惰性加载不报错） |
| DSH | `dsh web`，适配版本 `0.1.0-rc.6` |
| PowerShell | 5.1+（WPF 程序集为 Windows 系统自带） |
| Node | ≥ 18 |

## 安装

在仓库目录执行（默认 `web` profile）：

```powershell
.\install.ps1

# 自定义 profile / DSH 目录 / 非交互替换旧注册
.\install.ps1 -Profile web -DSHHome "$env:USERPROFILE\.dsh" -Force
```

安装脚本会：

1. 复制（或更新）包到 `$DSH_HOME/profiles/node_modules/@featboy/dsh-approval-popup/`。
2. 合并注册行到 `$DSH_HOME/profiles/<Profile>/cordis.patch.yml` —— 追加
   `- insert:` 块，绝不改动已有内容；幂等。
3. 若已有 `approval-popup` 行指向**其他包**（如旧的 `@deepseek-ai` 副本），
   会告警并在确认（或 `-Force`）后**整块替换**——两个授权插件同时运行会
   在 HTTP 路由上冲突。

完成后**重启 `dsh web`**（宿主插件启动时装载）。

再次运行安装脚本会更新已安装的包文件，但不会重复添加或改写已有的正确注册。

## 卸载

```powershell
.\uninstall.ps1          # 可选：-Profile / -DSHHome
```

只删除 `approval-popup` 的 insert 块（其他注册与你的内容原样保留）并移除包
目录。重启 `dsh web` 生效。

## 配置

弹窗外观与行为参数通过 `cordis.patch.yml` 的插件行配置：

```yaml
- insert:
    - id: approval-popup
      name: '@featboy/dsh-approval-popup'
      config:
        width: 380            # 窗口宽（DIP）
        height: 230           # 窗口高
        edge: 16              # 距屏幕边缘间距
        gap: 12               # 堆叠间距
        maxSlots: 8           # 最大同时弹窗数
        enterMs: 500          # 滑入动画时长
        exitMs: 350           # 滑出动画时长
        pulseMs: 400          # 闪烁单次脉动时长
        pulseDurationMs: 3200 # 闪烁总时长
        pollMs: 1000          # Web UI 同步退场轮询间隔
        resubscribeMs: 5000   # mux 断流重订阅延迟
        accent: '#F5C518'           # 主题色（边框/授权按钮/辉光）
        background: '#141619'       # 卡片底色
        rejectBackground: '#262A33' # 拒绝按钮底色
        reasonBackground: '#1D2027' # 原因文本框底色
        reasonBorder: '#2C3039'     # 原因文本框描边
```

无效值（非正数、非法 `#RRGGBB`）自动回退默认；未知键忽略。

**调试日志**（默认关闭）：在 `dsh web` 进程环境中设置
`DSH_APPROVAL_POPUP_DEBUG=1`（或 `true`/`yes`/`on`），诊断信息写入
`%TEMP%\dsh-approval-popup.log`。

## 工作原理

```
approval/request（任意会话）
  → api-proxy 在 mux 帧流广播 approval/requested
  → 本插件（订阅 ctx.apiProxy.events.mux）以请求信息 + options 派生 popup.ps1
  → popup.ps1（WPF）在右下角滑入；每秒轮询
    GET /api/approval-popup/status?approvalId=…
  → 授权/拒绝把 { rpcId, sessionId, approvalId, outcome } POST 到
    POST /api/approval-popup/respond，转发 ctx.apiProxy.respond
    （与浏览器审批 UI 完全相同的路径）→ 工具调用继续、会话 UI 同步
  → 若请求已在 Web UI 处理，轮询发现 pending=false，弹窗自动滑出
```

插件为纯宿主端：无需浏览器包、无需前端重建。端点仅限 loopback
（Host 头围栏）、只读/决策——不写文件、不访问 localhost 之外的网络。

## 故障排查

- **弹窗不出现**：设 `DSH_APPROVAL_POPUP_DEBUG=1` 后查看
  `%TEMP%\dsh-approval-popup.log`：有 `spawned` 无对应结果 = 弹窗进程被系统
  拦截（锁屏/非交互会话）；无 `spawned` = mux 订阅未运行（看 `dsh web`
  控制台里的 `[approval-popup]` 警告）。
- **弹窗立即消失**：请求已在其他渠道处理（设计如此）；可在会话 UI 复核。
- **中文乱码**：确保 `popup.ps1` 保留 UTF-8 **BOM**（install 脚本按字节复制；
  某些编辑器会剥离 BOM——重新加回或重跑 install.ps1）。

## 开发

零运行时依赖。测试套件（无需 npm install）：

```powershell
node test/unit.test.mjs            # 纯逻辑
node test/e2e-endpoints.test.mjs   # mock ctx 端点测试
pwsh test/popup-syntax.test.ps1    # PS 语法 + BOM + XAML（仅 Windows）
pwsh test/install.test.ps1         # 安装/卸载（临时 DSH 目录）
```

CI（GitHub Actions）在 ubuntu-latest 与 windows-latest 全量执行。

## 兼容性

- DSH：适配 `0.1.0-rc.6`。DSH API 仍在演进，请以本 README/CHANGELOG 标注的
  版本为准。
- Peer 依赖：`@deepseek-ai/dsh-host-apiproxy`（由 DSH 宿主提供——运行时本身
  **零**外部 import）。

## 许可证

[MIT](LICENSE) © 2026 FeatBoy
