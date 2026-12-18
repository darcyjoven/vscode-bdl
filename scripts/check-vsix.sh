#!/usr/bin/env bash
# check-vsix.sh —— VSIX 内容自检（CI 与本地同一份，避免魔法数字）
#
# 用法： bash scripts/check-vsix.sh <路径.vsix> --dev|--platform
#   --dev       开发包（不含二进制）：只要有语法/语言配置/dist/初始化脚本即可
#   --platform  平台包：额外必须有 bin/bdl-lsp、bin/tiptop、bin/BUILD-INFO.json
#
# 判定方式：必需文件清单 + 禁止文件清单（而不是"文件数 ≤ N"）——
# 之前用 count>15 的魔法数字，正常加两个文档就误报，还把"脚本必须打进包"这条漏掉了。
#
# 为什么不用 `unzip -l`：
#   Windows 的 Git Bash **不带** unzip。bundle-vsix.yml 的 win32 job 实测报
#   "unzip: command not found"——包已经打好（8.5M），却在校验这一步挂掉，
#   白白重跑四平台构建。改用 scripts/vsix-ls.mjs（Node，跨平台、零依赖）。
set -euo pipefail

VSIX=${1:-}
MODE=${2:-}
[ -n "$VSIX" ] && [ -f "$VSIX" ] || { echo "用法: check-vsix.sh <路径.vsix> --dev|--platform"; exit 2; }
case "$MODE" in --dev|--platform) ;; *) echo "必须给 --dev 或 --platform"; exit 2 ;; esac

# 脚本自身所在目录（不依赖调用方的工作目录）
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LS_TOOL="$HERE/vsix-ls.mjs"

# 条目清单只取一次：原来每次 require 都跑一遍 unzip -l（十几次），
# 现在解析一次中央目录即可。
ENTRIES="$(mktemp)"
trap 'rm -f "$ENTRIES"' EXIT
node "$LS_TOOL" "$VSIX" > "$ENTRIES"

# require —— 字面量断言（固定路径必须存在）
#
# 用 grep -F：$1 是**字面文件名**（含 "."），正则模式下 "." 是通配符，
# 那样 icon.png 会被 iconXpng 误判为"存在"。原来的写法就有这个隐患，
# 这里一并修掉。
require() {
  grep -qxF "extension/$1" "$ENTRIES" || { echo "VSIX 缺少 extension/$1"; exit 1; }
}
# require_glob —— 正则断言（用于 Windows 的 .exe 可选后缀等）
# 平台二进制在 Windows 是 .exe，用正则断言
require_glob() {
  grep -qE "^extension/$1$" "$ENTRIES" || { echo "VSIX 缺少匹配 $1 的条目"; exit 1; }
}
# 注意：vsce 打包时会把根文件改名（README.md → readme.md、LICENSE → LICENSE.txt）
require_glob 'package\.json'
require_glob '(README|readme)\.md'
require_glob '(LICENSE|license)(\.txt)?'
for f in icon.png dist/extension.js \
         syntaxes/bdl.tmLanguage.json syntaxes/per.tmLanguage.json \
         language-configuration/bdl.json language-configuration/per.json \
         scripts/init-project/init-project.sh \
         scripts/init-project/init-project.ps1 \
         scripts/init-project/detect-encoding.py \
         scripts/init-project/templates/gitignore \
         scripts/init-project/templates/settings.example.json; do
  require "$f"
done
if [ "$MODE" = "--platform" ]; then
  require_glob 'bin/bdl-lsp(\.exe)?'
  require_glob 'bin/tiptop(\.exe)?'
  require "bin/BUILD-INFO.json"
fi

# 禁止：仓库内部实现与工程文件；scripts/ 只允许 init-project/
#
# 三类各自 grep 后**分别打印**（不合并成一个变量再 printf）：
# 命令替换会吃掉尾部换行，合并后两类文件名会粘成一行
# （"extension/src/a.tsextension/docs/b.md"），排查时看不清有几个文件。
BAD=$(grep -E '^extension/(src|test|\.github|node_modules|dist-vsix|out|coverage)/|^extension/[^/]*\.(map|vsix|log)$|^extension/(esbuild\.mjs|tsconfig\.json|package-lock\.json)$' "$ENTRIES" || true)
# docs/ 只允许截图（docs/images/**）
DOCS=$(grep -E '^extension/docs/' "$ENTRIES" | grep -vE '^extension/docs/images/' || true)
OTHERSCRIPTS=$(grep -E '^extension/scripts/' "$ENTRIES" | grep -vE '^extension/scripts/init-project/' || true)
if [ -n "$BAD$OTHERSCRIPTS$DOCS" ]; then
  echo "VSIX 夹带了不该进包的文件："
  for group in "$BAD" "$OTHERSCRIPTS" "$DOCS"; do
    [ -n "$group" ] || continue
    printf '%s\n' "$group" | sed '/^$/d' | sed 's/^/  /'
  done
  echo "（提示：docs/ 只允许 docs/images/ 截图；scripts/ 只允许 scripts/init-project/）"
  exit 1
fi

# 暴涨护栏：只防"忽略规则整体失效"，不当作精确值
count=$(wc -l < "$ENTRIES" | tr -d ' ')
echo "VSIX 内容自检通过（${MODE}）：$count 个条目"
if [ "$count" -gt 60 ]; then
  echo "VSIX 条目数暴涨（${count}），检查 .vscodeignore"; exit 1
fi
