#!/usr/bin/env bash
# 把同一个 Secret 批量写入一组仓库（gh secret set），全程不打印密钥值。
#
# 用法：
#   scripts/sync-repo-secrets.sh NAME --repos "owner/a owner/b" [--from-env VAR] [--dry-run]
#   scripts/sync-repo-secrets.sh NAME --repos-file repos.txt
#
# 取值顺序：--from-env 指定的环境变量 → 与 NAME 同名的环境变量 → 管道 stdin → 交互式隐藏输入。
# repos.txt 每行一个 owner/repo，# 开头为注释。
set -euo pipefail

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

name="" repos=() env_var="" dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repos) read -r -a list <<<"${2:?--repos 需要参数}"; repos+=("${list[@]}"); shift 2 ;;
    --repos-file)
      while IFS= read -r line; do
        line="${line%%#*}"; line="$(xargs <<<"$line")"
        [ -n "$line" ] && repos+=("$line")
      done < "${2:?--repos-file 需要参数}"
      shift 2 ;;
    --from-env) env_var="${2:?--from-env 需要参数}"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) usage ;;
    -*) echo "未知参数：$1" >&2; usage 1 ;;
    *) [ -z "$name" ] || { echo "只能指定一个 Secret 名" >&2; exit 1; }; name="$1"; shift ;;
  esac
done

[ -n "$name" ] || { echo "缺少 Secret 名" >&2; usage 1; }
[[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "Secret 名不合法：$name" >&2; exit 1; }
[ "${#repos[@]}" -gt 0 ] || { echo "缺少目标仓库（--repos 或 --repos-file）" >&2; exit 1; }
command -v gh >/dev/null || { echo "需要先安装并登录 GitHub CLI（gh auth login）" >&2; exit 1; }

src="${env_var:-$name}"
if [ -n "${!src:-}" ]; then
  value="${!src}"; from="环境变量 \$$src"
elif [ ! -t 0 ]; then
  value="$(cat)"; from="stdin"
else
  read -r -s -p "输入 ${name} 的值（不回显）：" value; echo >&2; from="交互输入"
fi
[ -n "$value" ] || { echo "Secret 值为空，已中止" >&2; exit 1; }

echo "Secret ${name}：来自${from}，长度 ${#value}，目标 ${#repos[@]} 个仓库$([ "$dry_run" = 1 ] && echo '（dry-run，不写入）')"
failed=0
for repo in "${repos[@]}"; do
  if [ "$dry_run" = 1 ]; then
    echo "  [dry-run] gh secret set ${name} --repo ${repo}"
  elif printf '%s' "$value" | gh secret set "$name" --repo "$repo" >/dev/null; then
    echo "  ✓ ${repo}"
  else
    echo "  ✗ ${repo}" >&2; failed=$((failed + 1))
  fi
done
unset value
[ "$failed" -eq 0 ] || { echo "${failed} 个仓库写入失败" >&2; exit 1; }
