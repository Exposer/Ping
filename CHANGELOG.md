# Changelog / 更新日志

All notable changes to this project are documented here.
本项目的所有重要变更记录于此。

## [Unreleased] / 未发布

### Fixed / 修复

- **Stop right after Start** — a Stop pressed before the queued sessions had started no longer gets lost, so the run no longer begins pinging after it (or after its tab was closed). Sessions now start only for the run that is still current.
  **启动瞬间点停止** — 队列中的会话还没开始时就按下的停止不再丢失：运行不会再在停止（或关闭该标签页）之后开始 ping。会话只为仍然有效的运行启动。
- **Summary counts the in-flight packet** — pressing Stop while a reply is still pending now reports that packet as transmitted, and therefore lost, the way `ping`'s own summary does; the totals previously dropped it.
  **统计包含在途数据包** — 等待回包时按停止，该包现在会计为已发送（因而计为丢失），与 `ping` 自身的统计一致；此前它不会计入总数。
- **Loss alerts on time and visible** — notification permission is requested when a run with alerts enabled starts, not when the first alert fires, so the alert is no longer delayed by the prompt and a late grant can't post it after the run ended. Alerts also show as banners while the app is frontmost, which they previously did not.
  **丢包告警及时可见** — 通知权限在开启告警的运行开始时申请，而不是在第一次告警时才申请，告警不再被授权弹窗拖延，运行结束后才授权的通知也不会迟到。应用在前台时告警也会显示横幅，此前不会。
- **ICMP reply source check** — Echo replies are now matched against the pinged host's address, so a random ICMP identifier collision between concurrent target tabs can no longer attribute another host's reply to this run and skew loss/RTT statistics.
  **回包源地址校验** — Echo Reply 现在会与目标地址比对，多标签页并发时随机 ICMP identifier 碰撞不会再把他机的回包计入本次运行，丢包率/RTT 统计不再被污染。
- **Non-fatal socket buffer options** — `SO_SNDBUF`/`SO_RCVBUF` failures no longer abort a run; only `IP_TTL` is required for a working socket.
  **socket 缓冲区选项不再致命** — `SO_SNDBUF`/`SO_RCVBUF` 设置失败不再导致 ping 失败，仅 `IP_TTL` 失败才报错。
- **Checksum field zeroed before summing** — when rewriting a prebuilt request, the checksum field is cleared first, as the checksum algorithm requires.
  **校验和求和前清零** — 改写预构建的请求包时先清零校验和字段（校验和算法要求）。

### Changed / 改进

- **Prebuilt packets and buffers** — the echo request and receive buffer are built once per run instead of per packet (up to 64KB of allocation per ping before); each ping only rewrites the sequence bytes and checksum, in place.
  **预构建请求包与缓冲区** — 请求包和接收缓冲区每次运行只构建一次（此前每个包最多分配 64KB），每包仅改写 sequence 和校验和，且原地复用。
- **Status bar at narrow widths** — the minimum window width is 700, and when long round-trip times make one row wider than the window, the round-trip statistics move to a second row instead of being clipped.
  **窄窗口下的状态栏** — 最小窗口宽度为 700；RTT 很长使一行装不下时，统计改到第二行显示，不再被裁掉。
- **Single window** — `WindowGroup` replaced by `Window`, so Cmd+N can no longer open additional, fully independent windows, matching the app's single-window design.
  **单窗口** — `WindowGroup` 改为 `Window`，Cmd+N 不再能打开互相独立的额外窗口，符合单窗口工具的定位。
- **Safer log file names** — control characters are stripped along with `:` and `/` when deriving export file names.
  **更安全的日志文件名** — 导出文件名在去除 `:` 和 `/` 的基础上同时过滤控制字符。

## [1.2] - previous release

### Added / 新增

- Per-tab log export: copy all output to the clipboard or save to a text file.
  单标签页日志导出：一键复制全部输出到剪贴板，或保存为文本文件。
- Timestamps in exported log lines.
  导出日志行带时间戳。
- Loss alert: system notification when packet loss crosses a configurable threshold (once per run).
  丢包告警：丢包率达到可配置阈值时发送系统通知（每次运行最多一次）。
- Multi-target ping: one tab per target, each with its own output and statistics, started and stopped together.
  多目标 ping：每个目标一个标签页，各自独立的输出与统计，统一开始/停止。

### Fixed / 修复

- Auto-scroll no longer stops once the line cap is reached; sequence numbers on the wire are displayed correctly; Stop during hostname resolution no longer prints a stale PING header.
  达到行数上限后自动滚动不再失效；正确显示线上实际序号；域名解析期间点停止不再打印多余的 PING 头。
- Ping pacing after fast failures (no route, TTL exceeded); Stop is prompt; app bundle is signed outside iCloud-synced folders.
  快速失败（无路由、TTL 耗尽）后的发送节奏修复；停止更迅速；在 iCloud 同步目录之外签名。

## [1.1]

- Fixed auto-scroll cap, sequence display mismatch, and stop during resolve.
  修复自动滚动上限、序号显示不一致、解析期间停止的问题。

## [1.0]

- Initial release: real ICMP ping over an unprivileged datagram socket, multiple options, bilingual (中文/English) interface, light/dark/system appearance.
  首个版本：基于非特权 DGRAM socket 的真实 ICMP ping，支持多种参数，中英双语界面，浅色/深色/跟随系统外观。
