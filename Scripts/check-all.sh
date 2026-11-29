#!/usr/bin/env bash
# 三道门一起跑：架构（check-architecture.sh）+ 语言级（SwiftLint）+ 项目级（check-project.py）。
#
# 分工：
#   check-architecture.sh  分层/import 白名单/场景互调/组合根（U-10 也转调它）
#   check-lint.sh          SwiftLint：尺寸、复杂度、参数、强制解包（U-01/03/04/05/06/08/27/28）
#   check-project.py       预算/重复/schema/文档引用/白名单/测试卫生（U-02/07/09/11…26）
#
# 用法：
#   Scripts/check-all.sh             # 评审节点第一步：只看本次改动，不跑编译
#   Scripts/check-all.sh --full      # 全仓体检：所有已实现规则，不跑编译
#   Scripts/check-all.sh --full --gate   # 发布/合并前：WARN 也阻塞
#   Scripts/check-all.sh --full --build  # 额外跑编译（分钟级）
#
# 退出码（与移植口径一致）：0 全部通过；1 有违规；2 工具或输入不可信（不许当 PASS）。
set -uo pipefail
cd "$(dirname "$0")/.."

mode=changed
gate=0
build=0
for arg in "$@"; do
    case "$arg" in
        --full) mode=full ;;
        --changed) mode=changed ;;
        --gate) gate=1 ;;
        --build) build=1 ;;
        -h|--help) awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; exit 0 ;;
        *) printf 'ERROR 未知参数 %s（见 --help）\n' "$arg"; exit 2 ;;
    esac
done

exit_code=0
record() {
    local code=$1 name=$2
    case "$code" in
        0) printf 'PASS  %s\n' "$name" ;;
        1) printf 'FAIL  %s\n' "$name"; exit_code=1 ;;
        *) printf 'ERROR %s（exit=%d，工具或输入不可信）\n' "$name" "$code"; exit_code=2 ;;
    esac
}

printf '== 架构门 ==\n'
bash Scripts/check-architecture.sh
record $? "check-architecture.sh"

printf '\n== 语言级（SwiftLint）==\n'
if (( gate )); then
    Scripts/check-lint.sh --gate
    record $? "check-lint.sh --gate"
else
    Scripts/check-lint.sh
    record $? "check-lint.sh"
fi

printf '\n== 项目级规则 ==\n'
project_args=()
(( gate )) && project_args+=(--gate)
if [[ "$mode" == changed ]]; then
    project_args+=(--changed)
else
    project_args+=(--report)
fi
(( build )) && project_args+=(--build)
PYTHONDONTWRITEBYTECODE=1 python3 Scripts/check-project.py "${project_args[@]}"
record $? "check-project.py ${project_args[*]:-report}"

printf '\n'
case "$exit_code" in
    0) printf '全部通过（%s%s）\n' "$mode" "$([[ $build == 1 ]] && echo '，含编译')" ; exit 0 ;;
    1) printf '有违规：按上面的 FAIL 行逐条修；不要调阈值或改基线\n'; exit 1 ;;
    *) printf '工具或输入不可信：先修环境，不能当通过\n'; exit 2 ;;
esac
