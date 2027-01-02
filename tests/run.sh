#!/bin/bash
# mactidy 的测试。不需要编译，直接 bash tests/run.sh。
#
# 为什么要测：why 判断错了会给错建议；fix 判断错了会结束错的进程（比如把用户自己的浏览器
# 当成测试残留、把托管着 AI 会话的终端当成遗留进程）。所以分两部分：
#   1. 回放：tests/fixtures/<场景>.cap 是脱敏后的现场（格式见 mactidy 里的 capture），
#      why --replay 读它，输出和可结束清单分别跟 <场景>.out、<场景>.act 逐字比对；
#      再对几条关键规则单独断言，改坏规则时报错信息能直接指出是哪条。
#   2. fix：起真实的 sleep 进程，手写状态文件，验证核对（pid 复用、程序路径变了、保护名单、
#      编号过期）会拒绝，核对通过时真的结束、连子进程一起结束、不理 TERM 的要 --kill 才结束。
# 更新期望输出：UPDATE=1 bash tests/run.sh（改完逐条看 git diff，确认变化是有意的）。

cd "$(dirname "$0")/.." || exit 1
MT=${MT:-./mactidy}   # 变异检查时指向改坏的副本
T=$(mktemp -d "${TMPDIR:-/tmp}/mactidy-test.XXXXXX") || exit 1
KIDS=""
cleanup() { [ -n "$KIDS" ] && kill -KILL $KIDS 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
export MACTIDY_STATE_DIR="$T/state" MACTIDY_TERM_WAIT=1 MACTIDY_SAMPLE_SECS=1
export MACTIDY_LOG_DIR="$T/logs"       # 默认没有历史，本机真实的采样日志不能混进回放结果
export LC_ALL=C TZ=Asia/Shanghai       # 历史回看按本地时间显示钟点，测试固定时区

pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; [ -n "$2" ] && printf '%s\n' "$2" | sed 's/^/      /'; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "$3"; fi; }
state_body() { sed 1d "$MACTIDY_STATE_DIR/last-why.tsv"; }

# ---------------- 1. 回放 ----------------
for cap in tests/fixtures/*.cap; do
  name=${cap%.cap}; n=$(basename "$name")
  $MT why --brief --replay "$cap" > "$T/$n.out" 2>&1
  state_body > "$T/$n.act"
  if [ "$UPDATE" = 1 ]; then cp "$T/$n.out" "$name.out"; cp "$T/$n.act" "$name.act"; fi
  check "回放 $n：输出一致" "diff -u '$name.out' '$T/$n.out' > '$T/d' 2>&1" "$(cat "$T/d" 2>/dev/null)"
  check "回放 $n：可结束清单一致" "diff -u '$name.act' '$T/$n.act' > '$T/d' 2>&1" "$(cat "$T/d" 2>/dev/null)"
done

act() { cut -f2,3 "$T/$1.act"; }   # 类型<TAB>pid
has()  { act "$1" | grep -qx "$2"; }
lacks() { ! act "$1" | cut -f2 | grep -qx "$2"; }

check "编译：两路各自可以整路结束" "has builds \"$(printf 'tree\t4100')\" && has builds \"$(printf 'tree\t4200')\""
check "编译：两路并发时都是严重" "[ \$(grep -c '严重 · 编译' '$T/builds.out') -eq 2 ]"
check "编译：标出项目目录和发起的会话" "grep -q '项目 ~/proj/beta · 已 1 小时 35 分钟，疑似卡住 · 由 claude（pid 3002，会话 aaaaaaaa）' '$T/builds.out'"
check "编译：有效算力按降频打折（8 × 24% = 1.9 核）" "grep -q '有效算力 1.9 核（8 线程 × 频率上限 24%）' '$T/builds.out'"
check "编译：编译器子进程不单独列" "lacks builds 4101 && lacks builds 4202"
check "编译：微信小程序的 miniprogram-ci 算编译，记到发起它的会话（不是「忘了关的 dev server」）" "has minici \"$(printf 'tree\t3101')\" && grep -q '由 claude（pid 3001' '$T/minici.out' && ! grep -q 'dev server' '$T/minici.out'"
check "无头浏览器：跑了 10 小时的连子进程一起结束" "has headless \"$(printf 'tree\t6500')\""
check "无头浏览器：刚启动 10 分钟的不能列为可结束" "lacks headless 6600 && lacks headless 6601"
check "无头浏览器：用户自己的 Chrome 只能正常退出，主进程不能认成无头的" "has headless \"$(printf 'quit\t6000')\" && lacks headless 6001"
check "遗留：高占用的网页进程" "has leftovers \"$(printf 'term\t17783')\""
check "遗留：低占用的网页进程不列" "lacks leftovers 17790"
check "遗留：主程序已退出的 Helper" "has leftovers \"$(printf 'term\t5300')\""
check "遗留：父进程已退出的 vite" "has leftovers \"$(printf 'term\t5600')\""
check "遗留：构建目录里跑了 14 小时的开发版" "has leftovers \"$(printf 'term\t5400')\""
check "遗留：托管着 AI 会话的开发版不能结束" "lacks leftovers 5500 && grep -q '受保护（托管着 AI 会话）' '$T/leftovers.out'"
check "遗留：launchd 托管的服务不列" "lacks leftovers 5700"
check "遗留：cargo run 起来的程序算开发版，不算编译卡住" "has leftovers \"$(printf 'term\t5801')\" && lacks leftovers 5800 && ! grep -q '编译' '$T/leftovers.out'"
check "系统服务：coreaudiod 走授权框" "has audio \"$(printf 'admin\t236')\""
check "系统服务：列出第三方虚拟声卡" "grep -q 'BlackHole2ch' '$T/audio.out'"
check "系统服务：fileproviderd 是当前用户的，直接 TERM" "has audio \"$(printf 'term\t410')\""
check "开机风暴：标出刚开机" "grep -q '刚开机 · 开机 8 分钟' '$T/boot.out'"
check "开机风暴：主因是同时恢复的会话" "grep -q '主要原因：AI 会话 ×5' '$T/boot.out'"
check "保护名单：前台 App、AI 会话、终端、mactidy 自己都不在可结束清单里" "[ ! -s '$T/protected.act' ] && [ ! -s '$T/boot.act' ]"
check "不卡：说清楚现在不卡" "grep -q '现在不卡' '$T/calm.out'"
check "brief 不超过 20 行" "( for f in '$T'/*.out; do [ \$(wc -l < \"\$f\") -le 20 ] || exit 1; done )"

# ---------------- 2. fix ----------------
lst()   { ps -o lstart= -p "$1" | sed 's/ *$//'; }
cm()    { LC_ALL=en_US.UTF-8 ps -o comm= -p "$1"; }
alive() { case "$(ps -o state= -p "$1" 2>/dev/null)" in ''|Z*) return 1 ;; *) return 0 ;; esac; }
# mkstate 类型 pid 启动时间 程序路径 [时间戳]：写一份只有 1 号的状态文件
mkstate() {
  mkdir -p "$MACTIDY_STATE_DIR"
  printf '#mactidy-why\t%s\t50\n1\t%s\t%s\t%s\t%s\t-\t测试 · %s\n' "${5:-$(date +%s)}" "$1" "$2" "$3" "$4" "$(basename "$4")" > "$MACTIDY_STATE_DIR/last-why.tsv"
}
spawn() { "$@" & SP=$!; disown "$SP"; KIDS="$KIDS $SP"; sleep 0.2; }   # disown：不打印 Terminated 之类的作业提示

spawn sleep 300; p=$SP
mkstate term "$p" "$(lst "$p")" "$(cm "$p")"
$MT fix 1 < /dev/null > "$T/o" 2>&1
check "fix：核对通过就结束" "! alive $p && grep -q '已结束' '$T/o'" "$(cat "$T/o")"

spawn sleep 300; p=$SP
mkstate term "$p" "Thu Jan  1 00:00:00 2026" "$(cm "$p")"
$MT fix 1 < /dev/null > "$T/o" 2>&1
check "fix：启动时间对不上（pid 被复用）就拒绝" "alive $p && grep -q '已经不是原来那个进程' '$T/o'" "$(cat "$T/o")"

mkstate term "$p" "$(lst "$p")" "/bin/cat"
$MT fix 1 < /dev/null > "$T/o" 2>&1
check "fix：程序路径对不上就拒绝" "alive $p && grep -q '已经不是原来那个进程' '$T/o'" "$(cat "$T/o")"

mkstate term "$p" "$(lst "$p")" "$(cm "$p")" $(( $(date +%s) - 700 ))
$MT fix 1 < /dev/null > "$T/o" 2>&1
check "fix：编号超过 10 分钟就拒绝" "alive $p && grep -q '超过 10 分钟' '$T/o'" "$(cat "$T/o")"

mkstate term "$p" "$(lst "$p")" "$(cm "$p")"
$MT fix 9 < /dev/null > "$T/o" 2>&1
check "fix：没有的编号" "alive $p && grep -q '没有这个编号' '$T/o'" "$(cat "$T/o")"
kill -KILL "$p" 2>/dev/null

# 运行 mactidy 的 shell 是 mactidy 的上级，属于保护名单。放在子 shell 里测：
# 保护失效时被结束的是这个子 shell（退出码 143），而不是整个测试脚本
cat > "$T/inner.sh" <<'EOF'
me=$$
l=$(ps -o lstart= -p $me | sed 's/ *$//'); c=$(LC_ALL=en_US.UTF-8 ps -o comm= -p $me)
mkdir -p "$MACTIDY_STATE_DIR"
printf '#mactidy-why\t%s\t50\n1\tterm\t%s\t%s\t%s\t-\t测试 · bash\n' "$(date +%s)" "$me" "$l" "$c" > "$MACTIDY_STATE_DIR/last-why.tsv"
"$MT" fix 1 < /dev/null
EOF
MT=$MT bash "$T/inner.sh" > "$T/o" 2>&1; rc=$?
check "fix：mactidy 的上级进程受保护" "[ $rc -ne 143 ] && grep -q '保护名单里（mactidy 运行在它下面）' '$T/o'" "退出码 $rc
$(cat "$T/o")"

spawn sh -c 'sleep 300 & sleep 300 & wait'; p=$SP
kids=$(pgrep -P "$p" | tr '\n' ' ')
mkstate tree "$p" "$(lst "$p")" "$(cm "$p")"
$MT fix 1 < /dev/null > "$T/o" 2>&1
gone=1; for k in $p $kids; do alive "$k" && gone=0; done
check "fix：整路结束时子进程一起结束" "[ -n '$kids' ] && [ $gone = 1 ]" "子进程：$kids
$(cat "$T/o")"

spawn sh -c 'trap "" TERM; exec sleep 300'; p=$SP
mkstate term "$p" "$(lst "$p")" "$(cm "$p")"
$MT fix 1 < /dev/null > "$T/o" 2>&1
check "fix：不理 TERM 时不自动 KILL，提示 --kill" "alive $p && grep -q 'mactidy fix 1 --kill' '$T/o'" "$(cat "$T/o")"
$MT fix 1 --kill < /dev/null > "$T/o" 2>&1
check "fix：加 --kill 才强制结束" "! alive $p && grep -q '已强制结束' '$T/o'" "$(cat "$T/o")"

$MT fix < /dev/null > "$T/o" 2>&1
check "fix：不带编号、非交互时只列出不执行" "grep -q '非交互环境：只列出，不执行' '$T/o'" "$(tail -5 "$T/o")"

# ---------------- 3. 历史：回看、泄漏、why 里的最近 30 分钟 ----------------
# tests/fixtures/history/20270101.tsv 是合成的采样日志（08:00–21:00，每分钟一次）：08:00 开机风暴、
# 14:00 编译 + 降频、coreaudiod 全天从 50 MB 涨到 8.5 GB、15:00 起网页进程一直 120%；
# 还有不该报的：涨得快但是编译器的 rustc、涨得快但只跑了 1 小时的 node、内存大但不涨的进程
H=tests/fixtures/history
hrun() { MACTIDY_LOG_DIR=$H MACTIDY_NOW=1798808400 $MT "$@"; }   # 现在 = 2027-01-01 21:00
for spec in "at-1405:why --brief --at 14:05" "at-0805:why --brief --at 08:05" "ago-5m:why --brief --ago 5m" \
            "leaks:leaks" "recent:why --brief --replay tests/fixtures/builds.cap"; do
  name=${spec%%:*}; args=${spec#*:}
  hrun $args > "$T/h-$name.out" 2>&1
  [ "$UPDATE" = 1 ] && cp "$T/h-$name.out" "$H/$name.out"
  check "历史 $name：输出一致" "diff -u '$H/$name.out' '$T/h-$name.out' > '$T/d' 2>&1" "$(cat "$T/d" 2>/dev/null)"
done
check "回看编译：主因、降频、采样器变慢都说到" "grep -q '主要原因：编译' '$T/h-at-1405.out' && grep -q '频率上限最低 24%' '$T/h-at-1405.out' && grep -q '2 次单次超过 1 秒' '$T/h-at-1405.out'"
check "回看编译：内存按同一时刻合计（3.0 GB），不把先后跑的进程各自的峰值加在一起（约 7.3 GB）" "grep -q '内存合计最高 3.0 GB' '$T/h-at-1405.out'"
check "回看开机：认出开机风暴和同时恢复的会话" "grep -q '开机风暴' '$T/h-at-0805.out' && grep -q '主要原因：AI 会话 ×5' '$T/h-at-0805.out'"
sec() { awk -v s="$1" 'index($0, s) == 1 {on=1; next} /^[^ ]/ {on=0} on' "$T/h-leaks.out"; }
check "泄漏：coreaudiod 内存一直涨" "sec '内存一直涨' | grep -q 'coreaudiod（pid 236）50 MB → 8.5 GB'"
check "泄漏：普通应用慢慢涨（只靠斜率认出）" "sec '内存一直涨' | grep -q 'Slack Helper（pid 6100）300 MB → 3.0 GB，每小时 +2'"
check "泄漏：网页进程 CPU 降不下来" "sec 'CPU 降不下来' | grep -q 'com.apple.WebKit.WebContent（pid 17783）平均 120%'"
check "泄漏：编译类（哪怕跑了 11 小时、一直涨）不报" "! grep -Eq 'rustc|clang|SWBBuildService' '$T/h-leaks.out'"
check "泄漏：只跑了 1 小时的、内存不涨的、只偶尔冲高的都不报" "! grep -Eq 'node|Chrome Helper|claude|ffmpeg' '$T/h-leaks.out'"
check "why 带上最近 30 分钟" "grep -q '最近 30 分钟（采样 31 次）' '$T/h-recent.out'"
MACTIDY_LOG_DIR="$T/none" $MT leaks > "$T/o" 2>&1
check "没有历史时说清楚要先装采样器" "grep -q '先运行 mactidy monitor on' '$T/o'"
MACTIDY_LOG_DIR="$T/none" $MT why --ago 5m > "$T/o" 2>&1
check "没有历史时 --ago 也说清楚" "grep -q '先运行 mactidy monitor on' '$T/o'"
hrun why --at 25:99 > "$T/o" 2>&1
check "--at 时间写错给用法" "grep -q '用法' '$T/o'"
# tests/fixtures/history-gap：17:01 起的一次采样被饿住到 17:15（840 秒），17:30–17:58 之间没采上，17:58 之后再没采
# （2027-01-02 实测：负载 600 时后台优先级的采样器一次拖了 852 秒，回看却说「采样器那时没在跑」）
grun() { MACTIDY_LOG_DIR=tests/fixtures/history-gap MACTIDY_NOW=1798800000 $MT "$@"; }   # 现在 = 18:40
grun why --brief --at 17:08 > "$T/o" 2>&1
check "回看没数据：采样被饿住时说清楚拖了多久" "grep -q '采样器被饿住了，一次采样从 17:01 拖到 17:15（840 秒）' '$T/o'" "$(cat "$T/o")"
grun why --brief --at 17:45 > "$T/o" 2>&1
check "回看没数据：前后有采样时说清楚空档多长" "grep -q '前后两次采样在 17:30 和 17:58，中间 28 分钟没采上' '$T/o'" "$(cat "$T/o")"
grun why --brief --replay tests/fixtures/calm.cap > "$T/o" 2>&1
check "why：最近 30 分钟没采样时也说一句" "grep -q '最近 30 分钟没有采样数据：最后一次采样在 17:58（42 分钟前）' '$T/o'" "$(cat "$T/o")"

# ---------------- 4. 采样器 ----------------
# 用写好的 ps 输出和固定的「现在」，结果是确定的（真实 ps 受机器负载影响，忙的进程也可能只分到几个百分点）
L="$T/slogs"; SS="$T/sstate"; NOW1=$(date +%s); NOW2=$((NOW1 + 60))
srun() { MACTIDY_LOG_DIR=$L MACTIDY_STATE_DIR=$SS MACTIDY_SLOW_MS=${SLOW:-100000} MACTIDY_PS_FILE=${PSF:-} MACTIDY_NOW=${NOWX:-} $MT sample; }
mcount() { cat "$L"/2*.tsv | grep -c '^M'; }
prow() { awk -F'\t' -v p="$1" '$1=="P" && $3==p {print $6 "\t" $8 "\t" $9}' "$L"/2*.tsv | tail -1; }
cat > "$T/ps1" <<'EOF'
    1     0     0 Ss      0:10.00    20000  01-00:00:00 /sbin/launchd
  500     1   501 R       0:10.00    10000        10:00 /Users/me/bin/busy-loop
  600     1   501 S       0:05.00    10000        20:00 /usr/bin/old-job
 3001     1   501 S       0:00.00   900000     02:00:00 claude
 4100  3001   501 S       0:00.00    90000        01:00 /Users/me/.cargo/bin/cargo
 4101  4100   501 R       0:00.00   500000        00:50 /Users/me/.cargo/bin/rustc
EOF
cat > "$T/ps2" <<'EOF'
    1     0     0 Ss      0:10.00    20000  01-00:01:00 /sbin/launchd
  500     1   501 R       0:40.00    10000        11:00 /Users/me/bin/busy-loop
  600     1   501 S       0:00.50    10000        00:30 /usr/bin/old-job
  700     1   501 S       0:06.00    10000        00:20 /usr/bin/new-job
 3001     1   501 S       0:12.00   900000     02:01:00 claude
 4100  3001   501 S       0:00.00    90000        02:00 /Users/me/.cargo/bin/cargo
 4101  4100   501 R       0:45.00   700000        01:50 /Users/me/.cargo/bin/rustc
EOF
PSF="$T/ps1" NOWX=$NOW1 srun; PSF="$T/ps2" NOWX=$NOW2 srun
f=$(ls "$L"/2*.tsv | tail -1)
check "采样器：每次记一行机器状态，第一次没有上次可比、不记进程" "[ \$(mcount) -eq 2 ] && [ \$(awk -F'\t' '\$1==\"P\" && \$2==$NOW1' '$f' | wc -l) -eq 0 ]"
check "采样器：区间 CPU = 累计 CPU 时间差 ÷ 间隔（60 秒里用了 30 秒 = 50%）" "[ \"\$(prow 500)\" = \"\$(printf '50.0\t-\tbusy-loop')\" ]" "$(prow 500)"
check "采样器：两次之间新起的进程按它自己的累计时间算" "[ \"\$(prow 700 | cut -f1)\" = 10.0 ]" "$(prow 700)"
check "采样器：pid 被复用时当成新进程，不拿旧进程的时间相减" "[ \"\$(prow 600 | cut -f1)\" = 0.8 ]" "$(prow 600)"
check "采样器：粗分类（AI 会话、编译）" "[ \"\$(prow 3001 | cut -f2)\" = E ] && [ \"\$(prow 4101 | cut -f2)\" = A ] && [ \"\$(prow 4101 | cut -f1)\" = 75.0 ]"
check "采样器：日志权限 0600" "[ \$(stat -f %Lp '$f') = 600 ]"
check "采样器：只记短名，不记路径和命令行" "! awk -F'\t' '\$1==\"P\" && \$9 ~ /\//' '$f' | grep -q ."
check "采样器：记下单次耗时" "grep -Eq '^[0-9]+$' '$SS/sampler/last_ms'"
n0=$(mcount); SLOW=0 PSF="$T/ps2" srun; n1=$(mcount); PSF="$T/ps2" srun; n2=$(mcount); PSF="$T/ps2" srun; n3=$(mcount)
check "采样器：超过 1 秒写一条告警，并跳过下一次" "grep -q '^W' '$f' && [ $n1 = $((n0 + 1)) ] && [ $n2 = $n1 ] && [ $n3 = $((n1 + 1)) ]" "M 行数：$n0 $n1 $n2 $n3"
awk -F'\t' -v OFS='\t' 'NR==1 {$3 = 1} {print}' "$SS/sampler/last.tsv" > "$T/l" && mv "$T/l" "$SS/sampler/last.tsv"
PSF="$T/ps2" srun
check "采样器：开机时间变了记一条开机事件" "grep -q '^B' '$f'"
touch -t 202612200000 "$L/20261220.tsv"
PSF="$T/ps2" srun
check "采样器：超过 7 天的日志删掉" "[ ! -e '$L/20261220.tsv' ]"
rm -rf "$L" "$SS"; srun; sleep 2; srun      # 同一秒里跑两次间隔是 0，不记进程
check "采样器：真实 ps 也能跑通" "[ \$(mcount) -eq 2 ] && grep -q '^P' \"\$(ls '$L'/2*.tsv | tail -1)\""
$MT monitor plist > "$T/p.plist"
check "monitor：plist 合法，每 60 秒、跑 sample" "plutil -lint -s '$T/p.plist' && [ \"\$(plutil -extract StartInterval raw '$T/p.plist')\" = 60 ] && [ \"\$(plutil -extract ProgramArguments.2 raw '$T/p.plist')\" = sample ] && plutil -extract ProgramArguments.1 raw '$T/p.plist' | grep -q '^/'"
check "monitor：普通优先级，不用后台 QoS 和低优先级 IO（机器最卡时会被饿住）" "[ \"\$(plutil -extract ProcessType raw '$T/p.plist')\" = Standard ] && ! plutil -extract Nice raw '$T/p.plist' >/dev/null 2>&1 && ! plutil -extract LowPriorityIO raw '$T/p.plist' >/dev/null 2>&1"
# 机器很卡时，采样开头取时间和真正跑 ps 之间能隔好几分钟（2027-01-02 实测同一个进程的启动时间漂了 213 秒）
L2="$T/slogs2"; SS2="$T/sstate2"
s2run() { MACTIDY_LOG_DIR=$L2 MACTIDY_STATE_DIR=$SS2 MACTIDY_SLOW_MS=100000 MACTIDY_PS_FILE=$1 MACTIDY_NOW=$2 MACTIDY_META_NOW=$3 $MT sample; }
s2run "$T/ps1" $NOW1 $NOW1; s2run "$T/ps2" $NOW2 $((NOW2 - 200))
p2=$(awk -F'\t' '$1=="P" && $3==500 {print $6 "\t" $5}' "$L2"/2*.tsv)
check "采样器：ps 比开头晚 200 秒才跑时，启动时间和区间 CPU 仍按 ps 那一刻算" "[ \"$p2\" = \"$(printf '50.0\t%s' $((NOW2 - 660)))\" ]" "$p2"

# ---------------- 6. 三期：thermal / audio / index ----------------
# thermal：此刻的读数用写好的文件；历史用 tests/fixtures/history（负载低时满频，14:00 编译时降到 24%）
cat > "$T/therm" <<'EOF'
now 1798808400
boot 1798761480
ncpu 8
speed 29
sched 100
load1 17.0
load5 16.2
load15 12.0
model MacBookPro16,2
brand Intel(R) Core(TM) i7-1068NG7 CPU @ 2.30GHz
tlevel 147
hard_max 12
soft_max 41
cycles 669
rawmax 3418
design 5088
btemp 3120
ac Yes
watts 68
condition Service Recommended
EOF
MACTIDY_THERM_FILE="$T/therm" MACTIDY_LOG_DIR=$H $MT thermal > "$T/o" 2>&1
check "thermal：算出此刻最高能跑多快，低于标称频率时说清楚" "grep -q '最高只能跑 1.2 GHz，满血 4.1 GHz' '$T/o' && grep -q '比标称频率 2.3 GHz 还低' '$T/o'" "$(cat "$T/o")"
check "thermal：负载低时满频、满载时才降 = 散热跟不上持续满载，不是硬件故障" "grep -q '负载低时能回到满频（平均 100%），不是一直降频的硬件故障' '$T/o' && grep -q '少开同时跑的任务' '$T/o'" "$(cat "$T/o")"
check "thermal：供电和电池" "grep -q '充电器 68 W · 电池 31 °C · 循环 669 次 · 容量剩 67% · 系统评估：Service Recommended' '$T/o'" "$(grep 供电 "$T/o")"
mkdir -p "$T/hot"
for i in $(seq 0 19); do printf 'M\t%d\t1.00\t1.00\t1.00\t40\t100\t60\t0\t100\t1798761480\t8\t60\n' $((1798800000 + i * 60)); done > "$T/hot/20270101.tsv"
MACTIDY_THERM_FILE="$T/therm" MACTIDY_LOG_DIR="$T/hot" $MT thermal > "$T/o" 2>&1
check "thermal：负载低时也降频 = 散热硬件的问题，不再建议「少开任务」" "grep -q '负载低时频率上限也只有 40%' '$T/o' && ! grep -q '少开同时跑的任务' '$T/o'" "$(cat "$T/o")"
printf 'now 1798808400\nncpu 8\nspeed \nsched \nload5 3.0\nmodel Mac14,2\nbrand Apple M2\n' > "$T/therm2"
MACTIDY_THERM_FILE="$T/therm2" $MT thermal > "$T/o" 2>&1; rc=$?
check "thermal：Apple 芯片没有频率上限读数时照常退出" "[ $rc -eq 0 ] && grep -q '没有 CPU 频率上限的读数' '$T/o' && ! grep -q 'awk' '$T/o'" "$(cat "$T/o")"

# audio：假的驱动目录（一个第三方、一个系统自带）；历史里 coreaudiod 从 50 MB 涨到 8.5 GB
HALT="$T/hal"
mkplist() { mkdir -p "$HALT/$1.driver/Contents"; printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>\n' "$2" "$3" > "$HALT/$1.driver/Contents/Info.plist"; }
mkplist Fake2ch com.example.fake2ch 1.2.3; mkplist AppleThing com.apple.audio.thing 1.0
MACTIDY_HAL_DIR="$HALT" MACTIDY_LOG_DIR=$H MACTIDY_NOW=1798808400 $MT audio > "$T/o" 2>&1
check "audio：列出第三方声卡驱动（版本、bundle id），不列系统自带的" "grep -q 'Fake2ch  1.2.3 · com.example.fake2ch' '$T/o' && ! grep -q AppleThing '$T/o'" "$(cat "$T/o")"
check "audio：从历史看出 coreaudiod 内存一直在涨" "grep -q '内存 50 MB → 8.5 GB' '$T/o'" "$(cat "$T/o")"
# 重启次数按 pid 数：采样器修好之前的日志里，同一个 pid 的启动时间漂过（差几分钟），不能数成重启
mkdir -p "$T/aud"
{ for i in 0 1 2 3 4 5; do printf 'M\t%d\t1.00\t1.00\t1.00\t100\t100\t60\t0\t100\t1798761480\t8\t60\n' $((1798800000 + i * 60)); done
  for i in 0 1 2; do printf 'P\t%d\t236\t1\t%d\t5.0\t40000\tC\tcoreaudiod\n' $((1798800000 + i * 60)) $((1798761500 + i * 100)); done   # 同一个 pid，启动时间漂了
  for i in 3 4 5; do printf 'P\t%d\t300\t1\t1798800100\t5.0\t40000\tC\tcoreaudiod\n' $((1798800000 + i * 60)); done; } > "$T/aud/20270101.tsv"
MACTIDY_HAL_DIR="$HALT" MACTIDY_LOG_DIR="$T/aud" MACTIDY_NOW=1798800400 $MT audio > "$T/o" 2>&1
check "audio：重启次数按 pid 数，同一个 pid 启动时间漂了不算重启" "grep -q '期间重启过 1 次' '$T/o'" "$(cat "$T/o")"

# index：临时目录里造几个项目。假的 mdfind：-onlyin -count 按路径给个数（p7 只有 5 个）；
# -name 照 Spotlight 的规则找，路径里有 .noindex 的不算（FAKE_ALL=1 时全算，模拟排除没生效）
IX="$T/idx"; mkdir -p "$IX" "$T/home"
cat > "$T/mdfind" <<'EOF'
#!/bin/bash
if [ "$1" = -onlyin ]; then case "$2" in *p7*) echo 5 ;; *) echo 500 ;; esac; exit 0; fi
[ "$1" = -name ] && find "$FAKE_ROOT" -name "*$2*" 2>/dev/null | if [ "$FAKE_ALL" = 1 ]; then cat; else grep -v '\.noindex/'; fi
exit 0
EOF
chmod +x "$T/mdfind"
mk() { mkdir -p "$IX/$1"; for i in 1 2 3; do echo x > "$IX/$1/f$i"; done; }
gitq() { git -C "$1" -c user.name=t -c user.email=t@example.com "${@:2}" >/dev/null 2>&1; }
mk p1/node_modules; mk p1/target; printf 'node_modules/\n/target\n' > "$IX/p1/.gitignore"; echo a > "$IX/p1/a.txt"
gitq "$IX/p1" init; gitq "$IX/p1" add .gitignore a.txt; gitq "$IX/p1" commit -m init   # .gitignore 写法对不上改名后的软链和 .noindex
mk p2/target                                                  # 有进程在用
mk p3/target.noindex; ln -s target.noindex "$IX/p3/target"    # 已经改过
mk p4/build; touch "$IX/p4/CMakeLists.txt"                    # 旁边有构建脚本的 build
mk p5/build                                                   # 普通的 build 目录
mk p6/node_modules; gitq "$IX/p6" init; gitq "$IX/p6" add -f node_modules/f1; gitq "$IX/p6" commit -m init   # 里面有被跟踪的文件
mk p7/target                                                  # 索引里只有零星几个
ixrun() { HOME="$T/home" FAKE_ROOT="${FAKE_ROOT:-$T}" MACTIDY_INDEX_ROOTS="$IX" MACTIDY_MDFIND="$T/mdfind" MACTIDY_PROBE_WAIT=${MACTIDY_PROBE_WAIT:-10} $MT index "$@"; }
ixrun > "$T/o" 2>&1
check "index：列出还被索引的构建目录（含旁边有 CMakeLists 的 build），不列已改过的、普通 build、零星几个文件的" "grep -q 'p1/node_modules  500' '$T/o' && grep -q 'p1/target' '$T/o' && grep -q 'p2/target' '$T/o' && grep -q 'p4/build' '$T/o' && ! grep -Eq 'p3/|p5/|p7/' '$T/o'" "$(cat "$T/o")"
ixrun fix > "$T/o" 2>&1
check "index fix：非交互又没加 -y 时不动" "[ ! -L '$IX/p1/node_modules' ] && grep -q '非交互环境' '$T/o'" "$(tail -3 "$T/o")"
spawn /bin/bash -c "cd '$IX/p2/target' && exec sleep 120"; busy=$SP
ixrun fix -y > "$T/o" 2>&1
check "index fix：改名加相对软链，原路径照常能用" "[ -L '$IX/p1/node_modules' ] && [ \"\$(readlink '$IX/p1/node_modules')\" = node_modules.noindex ] && [ -f '$IX/p1/node_modules/f1' ] && [ -L '$IX/p4/build' ]" "$(cat "$T/o")"
check "index fix：git 不会把软链和 .noindex 目录当成新文件" "[ -z \"\$(git -C '$IX/p1' status --porcelain)\" ]" "$(git -C "$IX/p1" status --porcelain)"
check "index fix：有进程在用的跳过，并说明是谁" "[ ! -L '$IX/p2/target' ] && grep -q \"p2/target：跳过，pid $busy（sleep）正在用它\" '$T/o'" "$(cat "$T/o")"
check "index fix：里面有被 git 跟踪的文件的跳过" "[ ! -L '$IX/p6/node_modules' ] && grep -q 'p6/node_modules：跳过，里面有被 git 跟踪的文件' '$T/o'"
check "index fix：探针没被索引、对照被索引了，才算确认" "[ \$(grep -c '已确认不再索引' '$T/o') -eq 3 ]" "$(cat "$T/o")"
check "index fix：探针和对照文件都删掉了" "! find '$T' -name 'mactidyprobe*' | grep -q ."
ixrun > "$T/o" 2>&1
check "index：改过的不再列出" "! grep -Eq 'p1/|p4/' '$T/o' && grep -q 'p2/target' '$T/o'" "$(cat "$T/o")"
mk p8/target; FAKE_ALL=1 ixrun fix -y > "$T/o" 2>&1
check "index fix：排除没生效时如实说" "grep -q 'p8/target：探针还是被索引了' '$T/o'" "$(cat "$T/o")"
mk p9/target; FAKE_ROOT="$T/nowhere" MACTIDY_PROBE_WAIT=5 ixrun fix -y > "$T/o" 2>&1   # Spotlight 什么都没索引到
check "index fix：连对照文件都没索引到时说没法确认，不能当成已排除" "grep -q 'p9/target：没法确认' '$T/o' && ! grep -q '已确认' '$T/o'" "$(cat "$T/o")"
ln -s "$IX" "$T/idxlink"; mk p10/target
HOME="$T/home" MACTIDY_INDEX_ROOTS="$IX
$T/idxlink" MACTIDY_MDFIND="$T/mdfind" $MT index > "$T/o" 2>&1
check "index：同一个目录从两个路径都能找到时只列一次" "[ \$(grep -c 'p10/target' '$T/o') -eq 1 ]" "$(cat "$T/o")"

# ---------------- 5. 体检本身还能跑 ----------------
$MT -n 3 > "$T/o" 2>&1
check "体检：能跑完，CPU 段用区间采样" "grep -q '按 1 秒内的 CPU 时间算' '$T/o' && grep -q '== 诊断与建议 ==' '$T/o'" "$(tail -5 "$T/o")"

printf '\n%d 通过，%d 失败\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
