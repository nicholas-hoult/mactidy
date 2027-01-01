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
export LC_ALL=C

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

# ---------------- 3. 体检本身还能跑 ----------------
$MT -n 3 > "$T/o" 2>&1
check "体检：能跑完，CPU 段用区间采样" "grep -q '按 1 秒内的 CPU 时间算' '$T/o' && grep -q '== 诊断与建议 ==' '$T/o'" "$(tail -5 "$T/o")"

printf '\n%d 通过，%d 失败\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
