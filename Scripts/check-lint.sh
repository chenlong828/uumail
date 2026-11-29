#!/usr/bin/env bash
# SwiftLint 门禁包装：语言级规则（.swiftlint.yml）+ 存量基线（Scripts/swiftlint-baseline.json）。
#
# 为什么需要包装而不是直接跑 swiftlint：
#   1. 本机 file sandbox 拦 ~/Library/Caches，SwiftLint 默认缓存目录不可写 → 统一 --no-cache；
#   2. 退出码要与移植来的判定口径对齐（0 通过 / 1 违规 / 2 工具或输入不可信），
#      而 SwiftLint 自己用 2 表示「有 error 级违规」、1 表示找不到文件、64 表示用法错误；
#   3. 基线路径、配置文件路径固定下来，避免每个人手敲参数产生不同的报告。
#
# 用法：
#   Scripts/check-lint.sh              # 只报告：列出基线之外的新违规，有 error 才 exit 1
#   Scripts/check-lint.sh --gate       # 门禁：warning 也算失败（对应来源的 WARN 阻塞 gate）
#   Scripts/check-lint.sh --write-baseline  # 管理态：把当前全部违规写进基线（只在代码修好后收窄用）
#
# 范围：默认只扫 Sources/（生产代码）。Tests/ 的夹具写法（try! 等）不进门禁，见提案 D10。
set -uo pipefail
cd "$(dirname "$0")/.."

CONFIG=.swiftlint.yml
BASELINE=Scripts/swiftlint-baseline.json
TARGET=Sources

mode=report
write_baseline=0
for arg in "$@"; do
    case "$arg" in
        --gate) mode=gate ;;
        --write-baseline) write_baseline=1 ;;
        --report) mode=report ;;
        -h|--help) awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; exit 0 ;;
        *) printf 'ERROR 未知参数 %s（见 --help）\n' "$arg"; exit 2 ;;
    esac
done

if ! command -v swiftlint >/dev/null 2>&1; then
    printf 'ERROR swiftlint 未安装：brew install swiftlint（本机 2026-11-29 实测可用版本 0.65.1）\n'
    exit 2
fi

if [[ ! -f "$CONFIG" ]]; then
    printf 'ERROR 缺少配置文件 %s\n' "$CONFIG"
    exit 2
fi

if (( write_baseline )); then
    printf '写入基线 %s（当前全部违规将被吸收，只允许用于存量清算，不得用来咽下新增问题）\n' "$BASELINE"
    swiftlint lint --no-cache --quiet --config "$CONFIG" --write-baseline "$BASELINE" "$TARGET"
    code=$?
    # SwiftLint 在「有违规」时返回 2，但基线确实写成功了，所以只把其它返回码当失败
    if (( code != 0 && code != 2 )); then
        printf 'ERROR 写基线失败（swiftlint exit=%d）\n' "$code"
        exit 2
    fi
    entries=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$BASELINE" 2>/dev/null || echo '?')
    printf 'PASS 基线已更新：%s 条（%s）\n' "$entries" "$BASELINE"
    exit 0
fi

if [[ ! -f "$BASELINE" ]]; then
    printf 'ERROR 缺少基线文件 %s；首次接入先跑 Scripts/check-lint.sh --write-baseline 并人工确认\n' "$BASELINE"
    exit 2
fi

out=$(swiftlint lint --no-cache --quiet --config "$CONFIG" --baseline "$BASELINE" "$TARGET" 2>&1)
code=$?

# SwiftLint 只在 error 级违规时返回 2；warning 仍是 0，所以不能按退出码提前放行，
# 必须自己数 warning，否则 --gate 形同虚设（2026-11-29 实测踩过）。
case "$code" in
    0|2) ;;
    *)
        printf 'ERROR swiftlint 运行失败（exit=%d），输出：\n%s\n' "$code" "$out"
        exit 2
        ;;
esac

errors=$(printf '%s\n' "$out" | grep -c ': error: ')
warnings=$(printf '%s\n' "$out" | grep -c ': warning: ')

if (( errors == 0 && warnings == 0 )); then
    printf 'PASS  swiftlint：基线之外无新违规（%s）\n' "$TARGET"
    exit 0
fi

printf '%s\n' "$out" | grep -E ': (error|warning): ' | sed 's/^/        /'
printf '\n新增违规：error %d / warning %d（基线之外）\n' "$errors" "$warnings"

if (( errors > 0 )); then
    printf 'FAIL  swiftlint：%d 条 error 级新违规；修代码，不要改基线或阈值\n' "$errors"
    exit 1
fi

if [[ "$mode" == "gate" && $warnings -gt 0 ]]; then
    printf 'FAIL  swiftlint --gate：%d 条 warning 级新违规（report 模式不阻塞）\n' "$warnings"
    exit 1
fi

printf 'PASS  swiftlint：只有 %d 条 warning 级新违规（%s 模式不阻塞）\n' "$warnings" "$mode"
exit 0
