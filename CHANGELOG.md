# Changelog / 更新日志

All notable changes to this project are documented here.
本项目的所有重要变更记录于此。

## [Unreleased] / 未发布

### Fixed / 修复

- **Auto-scroll follows the bottom** — new output scrolls to the bottom marker, so following the latest output continues during a run.
  **自动滚动跟随到底部** — 新输出滚动到底部标记,运行过程中会继续跟随最新输出。

### Added / 新增

- **IPv6 support** — hosts are now resolved with `getaddrinfo(AF_UNSPEC)` and each returned address is tried in turn, so IPv6-only hosts and `::1` work. ICMPv6 Echo Request/Reply, Destination Unreachable, Packet Too Big and Time Exceeded are parsed, with the hop limit reported when the kernel supplies it via ancillary data; otherwise the `ttl=` segment is omitted instead of printing a misleading 0. IPv6 payloads are capped at 65,487 bytes.
  **IPv6 支持** — 主机改用 `getaddrinfo(AF_UNSPEC)` 解析，返回的每个地址依次尝试，纯 IPv6 主机和 `::1` 都能 ping。解析 ICMPv6 的 Echo、不可达、Packet Too Big、TTL 耗尽，hop limit 能从内核拿到就显示，拿不到就省略 `ttl=`，不打印误导性的 0。IPv6 包大小上限 65,487 字节。
- **Unit tests** — `PingCore` is now a library target with `Tests/PingCoreTests`: checksum vectors, echo-request building, `PingStats`, option clamping, and IPv4/IPv6 reply and error parsing. Run with `swift test`.
  **单测** — `PingCore` 拆成可测试的库目标，新增 `Tests/PingCoreTests`：校验和、请求包构造、`PingStats`、选项 clamp、IPv4/IPv6 回包和错误解析。用 `swift test` 运行。

### Fixed / 修复

- **Loss alert needs a minimum sample** — alerts now wait until at least 10 packets have been sent, so 1 sent / 1 lost (100%) no longer fires even a 50% threshold on the first packet.
  **丢包告警加最小样本** — 告警至少发满 10 个包后才判断，1 发 1 丢（100%）不会再在第一个包就触发 50% 的阈值。
- **Removing a tab while running** — removing a tab is now disabled during a run, matching add: previously a tab could be removed mid-run while the run group was still waiting for its session.
  **运行中禁用删标签页** — 删标签页在运行中也被禁用，与加标签页一致；此前运行中删 tab 会在运行组还在等该会话时停掉它。
- **Partial sends report correctly** — a `sendto` returning -1 and a partial send (0..<count) are now distinguished: the partial case no longer reports a stale `errno` (possibly 0 / "Success") as the cause.
  **部分发送报错修正** — `sendto` 返回 -1 和部分发送（0..<count）现在区分处理：部分发送不再把可能已过期甚至为 0 的 `errno` 当成原因报出来。
- **Option inputs clamp live** — values above the maximum are clamped as soon as they are typed, and values below the minimum on submit, so the field no longer shows a value the run will silently clamp at Start. Clamping the minimum live is deliberately deferred: it would break typing "0.5" (the intermediate "0" is below the 0.1 minimum).
  **选项输入实时 clamp** — 超出上限的值输入时立即 clamp，低于下限的值在提交时 clamp，输入框不再显示一个开始时才会被悄悄改掉的值。下限不在输入时 clamp 是有意的：那样会破坏 "0.5" 的输入（中间的 "0" 低于 0.1 的下限）。
- **Auto-scroll no longer steals the view** — scrolling up to read history pauses auto-scroll; a "回到最新" button appears, and scrolling back to the bottom (or tapping it) resumes following.
  **自动滚动不再抢夺视图** — 往上翻历史时自动滚动暂停，出现「回到最新」按钮；滚回底部或点按钮后恢复跟随。
- **Line trimming is amortised** — output lines are now trimmed 256 at a time instead of one per ping, so `removeFirst` no longer shifts the whole array on every packet in continuous mode.
  **行数清理分批进行** — 输出行改为每次清理 256 行，而不是每包清理 1 行，连续模式下不再每包都搬移整个数组。
- **Thread-safe timestamps** — exported-line timestamps now go through a locked shared `DateFormatter` instead of sharing an unguarded one.
  **时间戳线程安全** — 导出行的时间戳改走带锁的共享 `DateFormatter`，不再无保护地共享。
- **Single version source** — version and bundle id now live only in `Sources/PingCore/AppVersion.swift` (1.3.0 / build 4); `build_app.sh` reads them from there to generate `Info.plist`, instead of hardcoding 1.2 / 3 in the script. The bundle id is still the `com.example.Ping` placeholder and must be replaced before distribution.
  **版本单一来源** — 版本和 bundle id 只在 `Sources/PingCore/AppVersion.swift` 里（1.3.0 / build 4），`build_app.sh` 从那里读出生成 `Info.plist`，不再在脚本里硬编码 1.2 / 3。bundle id 仍是 `com.example.Ping` 占位符，分发前需要替换。

### Changed / 改进

- **O(1) checksums per ping** — only the sequence word changes between pings of one run, so each IPv4 packet's checksum is now an adjustment of a word sum computed once at init instead of re-summing the whole payload every time (up to 64KB per ping before).
  **每包校验和 O(1)** — 一次运行中只有 sequence 字变化，每个 IPv4 包的校验和改为对初始化时算好的字和做增量调整，不再每包重新求和（此前每包最多重算 64KB）。
- **Numerically stable statistics** — the running average and standard deviation now use Welford's method instead of subtracting two large sums of squares, keeping stddev accurate over long continuous runs.
  **数值稳定的统计** — 平均值与标准差改用 Welford 方法，不再用两个大数相减，长时间连续运行的标准差保持精确。
- **StdDev is documented as population stddev** — `PingStats.rtt.stddev` divides variance by n, not n-1, matching the system `ping` column; the doc comment now says so explicitly.
  **标准差注明为总体标准差** — `PingStats.rtt.stddev` 的方差除以 n 而非 n-1，与系统 `ping` 的口径一致，注释里现在明确写了这一点。
- **`PingCore` library split** — non-UI logic moved to `Sources/PingCore` (library target), UI stays in `Sources/Ping` (executable target). UI files import it only under `#if SWIFT_PACKAGE`; `build_app.sh` still compiles all sources together with `swiftc`, where the import is skipped.
  **拆出 `PingCore` 库** — 非 UI 逻辑移到 `Sources/PingCore`（库目标），UI 留在 `Sources/Ping`（可执行目标）。UI 文件只在 `#if SWIFT_PACKAGE` 下 import 它；`build_app.sh` 仍用 `swiftc` 把所有源文件一起编译，此时 import 会被跳过。

- **Stop right after Start** — a Stop pressed before the queued sessions had started no longer gets lost, so the run no longer begins pinging after it (or after its tab was closed). Sessions now start only for the run that is still current.
  **启动瞬间点停止** — 队列中的会话还没开始时就按下的停止不再丢失：运行不会再在停止（或关闭该标签页）之后开始 ping。会话只为仍然有效的运行启动。
- **Summary counts the in-flight packet** — pressing Stop while a reply is still pending now reports that packet as transmitted, and therefore lost, the way `ping`'s own summary does; the totals previously dropped it.
  **统计包含在途数据包** — 等待回包时按停止，该包现在会计为已发送（因而计为丢失），与 `ping` 自身的统计一致；此前它不会计入总数。
- **Loss alerts on time and visible** — notification permission is requested when a run with alerts enabled starts, not when the first alert fires, so the alert is no longer delayed by the prompt and a late grant can't post it after the run ended. Alerts also show as banners while the app is frontmost, which they previously did not.
  **丢包告警及时可见** — 通知权限在开启告警的运行开始时申请，而不是在第一次告警时才申请，告警不再被授权弹窗拖延，运行结束后才授权的通知也不会迟到。应用在前台时告警也会显示横幅，此前不会。
- **ICMP reply source check** — Echo replies are now matched against the pinged host's address, so a random ICMP identifier collision between concurrent target tabs can no longer attribute another host's reply to this run and skew loss/RTT statistics. ICMP errors are also matched against the quoted packet's protocol and destination, and malformed Echo Reply codes are ignored.
  **ICMP 回包校验** — Echo Reply 会与目标地址比对，ICMP 错误也会校验原始数据包的协议和目标地址，并忽略无效的 Echo Reply code，避免并发目标间 identifier 碰撞污染统计。
- **Session controls while running** — Adding a target is disabled during a run, so a newly created tab cannot appear idle while the other targets are pinging.
  **运行期间的标签控制** — 运行中禁用添加目标，避免其他目标正在 ping 时新建的标签页处于空闲状态。
- **Loss alert authorization race** — Alerts now wait for the permission decision before delivery and are canceled when the run ends, avoiding both missed alerts and late notifications. A stopped in-flight packet can trigger the configured threshold as it is counted as loss.
  **丢包告警授权时序** — 通知会等待授权结果后再发送，并在运行结束时取消，避免告警丢失或延迟到达；停止时计为丢失的在途数据包也会检查阈值。
- **Non-fatal socket buffer options** — `SO_SNDBUF`/`SO_RCVBUF` failures no longer abort a run; only `IP_TTL` is required for a working socket.
  **socket 缓冲区选项不再致命** — `SO_SNDBUF`/`SO_RCVBUF` 设置失败不再导致 ping 失败，仅 `IP_TTL` 失败才报错。
- **Checksum field zeroed before summing** — when rewriting a prebuilt request, the checksum field is cleared first, as the checksum algorithm requires.
  **校验和求和前清零** — 改写预构建的请求包时先清零校验和字段（校验和算法要求）。
- **Malformed IP header length ignored** — echo replies whose IPv4 header length is below the 20-byte minimum are now discarded instead of being parsed at the wrong offset.
  **忽略无效的 IP 头长度** — IPv4 头长度小于 20 字节最小值的 Echo 回包现在会被丢弃，不再错误偏移解析。
- **Notification denial re-checked per run** — a denied notification permission is no longer cached for the app's lifetime: the next run with alerts enabled asks again, so granting permission in System Settings takes effect without restarting the app.
  **通知拒绝状态每次运行重新检查** — 通知权限被拒绝后不再在应用生命周期内永久缓存：下次开启告警的运行会重新确认，在系统设置中授权后无需重启应用即可生效。
- **Long export file names capped** — file names derived from very long targets are truncated, so saving a log can't fail on the filesystem's filename length limit; a repeated Copy no longer loses its checkmark to the previous copy's timer.
  **导出文件名限长** — 过长目标派生的文件名会被截断，保存日志不再因文件系统文件名长度限制失败；重复点击复制时，勾选标记也不会被上一次复制的计时器提前清除。

- **Start button and tab titles follow the target field** — typing a target now enables Start and renames the tab right away; the window wasn't observing the tabs' targets, so both stayed stale until something else redrew it.
  **开始按钮和标签标题随目标输入更新** — 输入目标后「开始」按钮立即可用、标签标题立即更新；此前窗口没有监听各标签的目标，二者要等其他原因重绘才会刷新。
- **Idle tabs locked during a run** — the target field and presets of a tab that isn't pinging (its target was empty at Start) are disabled while the run lasts, so a target entered there no longer sits idle.
  **运行期间锁定空闲标签** — 开始时目标为空、未参与运行的标签页，其目标框和常用菜单在运行期间禁用，不会再出现输入了目标却不 ping 的情况。
- **Stop during a slow DNS lookup** — Stop now takes effect immediately while a hostname is still resolving, instead of waiting for the lookup to finish or time out.
  **DNS 解析缓慢时停止** — 主机名仍在解析时按停止会立即生效，不再等待解析完成或超时。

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
