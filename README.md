# mactidy

macOS 的体检与清理脚本：看清是谁在占 CPU、内存、磁盘，再把不需要的启动项和应用清掉。单个 bash 文件，兼容系统自带的 bash 3.2，不需要安装依赖。

## 效果

体检一次：CPU（含温度降频）、内存压力、各磁盘空间，再按应用合并 Helper 子进程后排行并给出建议。下图是真实运行的节选（只截了 CPU 和内存两段；应用排行里会出现你机器上的应用名，所以没放）。

![mactidy 体检节选：系统信息、CPU 使用率与负载、降频状态、内存压力](screenshots/health.jpg)

![mactidy -h：全部子命令](screenshots/help.jpg)

## 能做什么

| 命令 | 作用 | 会改动系统吗 |
|---|---|---|
| `mactidy` | 体检一次：CPU（含温度降频）、内存压力、各磁盘空间，按应用合并 Helper 子进程后排行，并给出建议 | 否 |
| `mactidy -w [秒]` | 持续刷新（默认 5 秒），Ctrl-C 退出 | 否 |
| `mactidy -n 数量` | 应用排行显示条数（默认 10） | 否 |
| `mactidy why [--brief]` | 现在为什么卡：瓶颈在哪、谁在占、属于哪一类、怎么处理，可以结束的项编上号。`--brief` 不带颜色、20 行以内，方便贴给别人或交给 AI 助手 | 否 |
| `mactidy fix [编号…] [--kill]` | 执行 `why` 给出的编号。动手前核对 pid、启动时间和程序路径，结束后复查 | 是，只动你选的编号 |
| `mactidy why --ago 20m` / `--at 14:05` | 回看那个时刻前后 5 分钟为什么卡（要先装采样器） | 否 |
| `mactidy leaks [-h 小时]` | 从历史里找内存一直涨、CPU 降不下来的进程（默认最近 24 小时） | 否 |
| `mactidy monitor on\|off\|status` | 装 / 卸 / 查看后台采样器（launchd 用户代理，每 60 秒一次） | `on` / `off` 会，`on` 先预览、确认后才装 |
| `mactidy thermal [--smc]` | 降频是任务太多引起的，还是散热硬件的问题：此刻最高能跑多快、历史上按负载分档的频率上限、充电器和电池。`--smc` 弹系统授权框读 CPU 温度和风扇转速 | 否 |
| `mactidy index [fix [-y]]` | 找出还被 Spotlight 索引的构建目录（target、node_modules、DerivedData 等）；`fix` 改名为 `.noindex` 再加软链 | `fix` 会，先列出、确认后才改 |
| `mactidy audio` | 系统音频服务（coreaudiod）的现状和历史，列出第三方声卡驱动 | 否 |
| `mactidy startup` | 列出启动项（登录项 / 后台代理 / 系统守护进程） | 否 |
| `mactidy startup off\|on 标签` | 关闭 / 恢复某个启动项（`launchctl disable`，随时可 `on` 恢复） | 是，先预览、确认后才改 |
| `mactidy apps [-d 天数]` | 列出应用的上次使用时间，标出超过 N 天（默认 90）没用的 | 否 |
| `mactidy jobs` | 列出后台定时任务：触发规则、状态、崩溃循环、日志新旧 | 否 |
| `mactidy uninstall 应用名` | 卸载应用：列出 `.app` 和 `~/Library` 下的残留，确认后**移到废纸篓**（不直接删除） | 是，先预览、确认后才改 |

## 安装

```bash
curl -fsSLo ~/.local/bin/mactidy https://raw.githubusercontent.com/nicholas-hoult/mactidy/master/mactidy
chmod +x ~/.local/bin/mactidy
```

或者直接克隆仓库后运行 `./mactidy`。

## 卡的时候

```bash
mactidy why        # 先看结论
mactidy fix 1 3    # 只处理你选的编号
```

`why` 的思路：卡 = 想跑的活 > 能跑的算力。

- **算力按降频打折**：有效核数 = 线程数 × 频率上限 × 调度上限（来自 `pmset -g therm`）。8 线程降到 24% 时只剩约 1.9 个核，这时负载 16 已经是排队 8 倍
- **CPU 用两次 `ps` 快照的累计 CPU 时间差**（默认间隔 3 秒），比 `ps %CPU` 的衰减平均准，也不用 `top`（慢，负载高时会卡住）
- **每个占用大户归一类，每类对应固定的处置**：

| 类 | 怎么认 | 处置 |
|---|---|---|
| 编译 | cargo、rustc、clang、xcodebuild、tsc 等，按最上层的构建进程分组，一组算一路 | 标出项目目录和发起它的会话；两路以上同时跑为严重，单路超过 1 小时标「疑似卡住」；可以整路结束 |
| 遗留 / 孤儿 | 跑了 2 小时以上的无头浏览器；主程序已退出的 Helper；高占用超过 30 分钟的网页进程；父进程已退出、跑了 12 小时以上的 dev server 或构建目录里的开发版 | 可以结束（需要你选编号） |
| 系统服务 | coreaudiod（内存 > 1 GB 或 CPU > 30%）、fileproviderd、WindowServer、Spotlight、XProtect 等，和基线比 | 能重启的给出重启办法；root 进程弹系统授权框，密码由你输入 |
| 应用 | 按 `.app` 合并后内存 > 2 GB，或已运行 3 天以上且一直占 CPU | 建议正常退出再打开，不强杀 |
| AI 会话 | claude、codex 等 | 只报告，不提供结束 |
| 远程桌面 / 录屏 | RustDesk、ToDesk、向日葵、TeamViewer、Parsec、OBS 等 | 没人在连就建议退出 |

**永远不会列为可结束的**：AI 会话、托管着 AI 会话的进程（终端、会话管理器）、运行 mactidy 的终端、前台应用、系统进程。`fix` 动手前还会再查一次。

`fix` 的步骤：pid、启动时间、程序路径三样都没变才动手（防止 pid 被复用后结束错进程）→ 发 TERM → 等 10 秒复查 → 还在的话问你要不要 KILL（非交互时要加 `--kill`）。App 只用「正常退出」，不强杀。`why` 的编号 10 分钟内有效，过期要重新跑。

## 刚才为什么卡、有没有泄漏

卡的那一下过去了，`why` 就只能看到现在。要回答「刚才」和「是不是在慢慢泄漏」，得有历史：

```bash
mactidy monitor on       # 装采样器（先显示要写入的 plist，确认后才装）
mactidy why --ago 20m    # 20 分钟前为什么卡
mactidy why --at 14:05   # 今天 14:05 前后
mactidy leaks            # 最近 24 小时内存一直涨、CPU 降不下来的进程
mactidy monitor status   # 最近一次采样、单次耗时、日志大小
```

- 采样器是一个 launchd 用户代理（`local.mactidy.sampler`），每 60 秒跑一次 `mactidy sample`，普通优先级。不用后台优先级：实测负载很高时后台优先级的采样一次要拖几分钟到十几分钟，最需要数据的时候反而没有数据；单次约 0.5 秒 CPU，不到一个线程的 1%。旧版装的是后台优先级，`monitor status` 会提示用 `monitor on` 更新
- 回看的时段没有数据时会说清楚原因：采样被饿住（从几点拖到几点）、前后有空档（多长，比如休眠），还是采样器没在跑
- 每次记一行机器状态（负载、降频、内存、磁盘），再加 CPU 前 10、内存前 10 和几个系统服务（coreaudiod、WindowServer、Spotlight 等）。**只记进程短名，不记命令行**（命令行里可能有 token）
- 日志在 `~/Library/Logs/mactidy/`，每天一个文件，权限 0600，只留 7 天，每天约 2–3 MB
- 单次超过 1 秒会记一条告警并跳过下一次，机器很卡时不再添乱；这条告警本身也说明那时确实很卡
- 装了采样器以后，`why` 会多一行「最近 30 分钟」的概况
- `leaks` 的判断：同一个进程（pid + 启动时间）内存每小时涨 200 MB 以上、持续 3 小时以上，或者系统服务超过上限（coreaudiod 1 GB）；CPU 平均 50% 以上、持续 30 分钟以上。编译器本来就是涨一阵、跑满一阵，不算

## 防患于未然：降频、Spotlight、声卡

```bash
mactidy thermal          # 降频是任务太多，还是散热坏了
mactidy index            # 哪些构建目录还在被 Spotlight 索引
mactidy index fix        # 改名为 .noindex 再加软链（先列出，确认后才改）
mactidy audio            # coreaudiod 和第三方声卡驱动
```

- **`thermal`**：Intel Mac 上读 `machdep.xcpm` 的倍频上限，算出此刻最高能跑多少 GHz。再从采样历史里按「负载是核数的几倍」分三档，看频率上限。负载低时也降频，说明是散热硬件的问题（风扇、积灰、硅脂）；只在持续满载时降频，是散热跟不上，先减少同时跑的任务。降到标称频率以下会单独指出：标称频率就是散热合格时满载也该守得住的频率。Apple 芯片没有这些读数，只显示系统的散热警告
- **`index`**：Spotlight 只认名字以 `.noindex` 结尾的目录，在目录里放 `.metadata_never_index` 实测无效。`index` 在家目录和开了索引的外接卷里找 4 层以内的构建目录，用 `mdfind -count` 问清每个目录有多少文件在索引里，不到 100 个的不列。`fix` 对每个目录：
  - 有进程的工作目录或打开的文件在里面的，跳过并说明是谁
  - 在 git 仓库里、里面有被跟踪文件的，跳过
  - 改名为 `X.noindex`，再建相对软链 `X → X.noindex`，原路径照常能用
  - 如果 `.gitignore` 的写法对不上软链或 `.noindex` 目录（比如 `node_modules/` 不匹配软链、`/target` 不匹配 `target.noindex`），把它们写进这个仓库的 `.git/info/exclude`（只在本机，不进提交）
  - 最后放探针确认：每个改过的目录里放一个文件，同一个卷上会被索引的地方放一个对照文件。对照被索引到了、探针没有，才算确认；对照都没索引到就如实说「没法确认」
  
  改名后 Spotlight 会清掉这些目录原来的条目（实测马上就清了），不用重建索引。不想改名的话，也可以在「系统设置 → Spotlight → 搜索隐私」里手动添加
- **`audio`**：第三方声卡驱动（`/Library/Audio/Plug-Ins/HAL` 下非 Apple 的）跑在系统音频服务里，出问题时会拖着 coreaudiod 一起涨内存、占 CPU。`audio` 列出驱动的版本、bundle id、安装日期，并从采样历史看 coreaudiod 的内存是不是一直在涨

## 说明

- 体检、`why`、`thermal`、`audio` 和各种列表都是只读的；会改动系统的只有 `fix`、`monitor on/off`、`index fix`、`startup off/on` 和 `uninstall`：`fix` 只动你选的编号，其余的会先列出要做什么，等你确认。
- `why` 会把可结束清单（编号、pid、启动时间、程序路径）存在 `~/Library/Caches/mactidy/`，权限 0600，不存完整命令行。
- `apps` 的「上次使用」是估算值（取 Spotlight 记录与偏好 / 窗口状态文件中较新的时间），只在菜单栏常驻的应用可能被低估。
- `uninstall` 的预览路径已测试；真实卸载请先看清预览列表再确认。

## 测试

```bash
bash tests/run.sh
```

不需要编译。`tests/fixtures/` 里是脱敏后的现场文件（两次 `ps` 快照、命令行、工作目录等），每个场景来自一次真实的卡顿：两路编译并发、测试没清理的无头浏览器、coreaudiod 泄漏、开机风暴等。`why --replay` 读这些文件，输出逐字比对；`fix` 用真实的 `sleep` 进程验证核对逻辑。`tests/fixtures/history/` 是合成的一天采样日志，用来测回看、`leaks`、`thermal` 的分档和 `audio` 的历史；`tests/fixtures/history-gap/` 测采样被饿住、有空档时的说明；采样器用写好的 `ps` 输出测区间 CPU 的算法。`index` 在临时目录里造几个项目，用一个按 Spotlight 规则行事的假 `mdfind` 测改名、git 忽略、占用检查和探针。改了判断规则、需要更新期望输出时用 `UPDATE=1 bash tests/run.sh`，再逐条看 diff。

## 许可

MIT 或 Apache-2.0 双协议，任选其一（见 `LICENSE-MIT`、`LICENSE-APACHE`）。
