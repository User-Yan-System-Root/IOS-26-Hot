#!/bin/bash
# ============================================================================
# build-on-mac.sh —— 在一台 macOS 上一键编出"带我们 5 个补丁"的 iOS 内核
#
#   用法（在 Mac 的终端里）：
#       bash build-on-mac.sh
#   或先下载再跑：
#       curl -O https://raw.githubusercontent.com/User-Yan-System-Root/IOS-26-Hot/master/build-on-mac.sh && bash build-on-mac.sh
#
#   需要的：macOS 12+、约 30 GB 空闲磁盘、能上网
#   成功标志：最后打印出 kernel.*.sweet 的完整路径（把那个文件发回给我即可）
#
#   预计耗时：首次 40–90 分钟（大部分时间在编译）
# ============================================================================
set -uo pipefail
say(){ printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
die(){ printf '\n\033[31m✗ %s\033[0m\n' "$*"; exit 1; }

REPO_URL=${REPO_URL:-https://github.com/User-Yan-System-Root/IOS-26-Hot.git}
WORK=${WORK:-$HOME/ios-build}
DXB_SHA=bd88697145b2d8008bbed951fef99795308262f0
mkdir -p "$WORK"; cd "$WORK"

say "0/6 环境检查"
[ "$(uname)" = "Darwin" ] || die "这个脚本要在 macOS 上跑（当前是 $(uname)）"
echo "  macOS: $(sw_vers -productVersion)"
echo "  磁盘空闲: $(df -h "$WORK" | awk 'NR==2{print $4}')"
command -v git >/dev/null || die "缺 git（装 Xcode Command Line Tools 即可）"
command -v python3 >/dev/null || die "缺 python3"

# Xcode Command Line Tools（提供 clang / ld / mig 等）
if ! xcode-select -p >/dev/null 2>&1; then
  say "需要安装 Xcode Command Line Tools（会弹窗，请点“安装”）"
  xcode-select --install 2>/dev/null || true
  echo "  等待安装完成（最多 40 分钟）…"
  for i in $(seq 1 240); do xcode-select -p >/dev/null 2>&1 && break; sleep 10; done
fi
xcode-select -p || die "Xcode Command Line Tools 仍未装好"
clang --version | head -1

# Homebrew 与构建脚本依赖
if ! command -v brew >/dev/null 2>&1; then
  say "安装 Homebrew（会提示输入密码）"
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || true
  [ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)"
  [ -x /usr/local/bin/brew ] && eval "$(/usr/local/bin/brew shellenv)"
fi
command -v brew >/dev/null || die "Homebrew 未装好"
say "装构建依赖 jq / gum / xcodes"
brew install jq gum 2>/dev/null || true
brew install xcodesorg/made/xcodes 2>/dev/null || true
for t in jq gum; do command -v $t >/dev/null || die "缺 $t（请手动 brew install $t）"; done

say "1/6 取源码（含我们 5 个补丁）"
if [ -d "$WORK/IOS-26-Hot/.git" ]; then
  cd "$WORK/IOS-26-Hot" && git pull --ff-only 2>/dev/null || true
else
  git clone --depth 1 "$REPO_URL" "$WORK/IOS-26-Hot" || die "克隆失败（检查网络）"
  cd "$WORK/IOS-26-Hot"
fi
echo "  补丁列表（末尾 6 个）:"; ls xnu/patches-26/ | tail -6

say "2/6 取构建脚本 dxb"
if [ ! -f "$WORK/dxb/build.sh" ]; then
  mkdir -p "$WORK/dxb"; cd "$WORK/dxb"
  git init -q . 2>/dev/null || true
  git remote add origin https://github.com/blacktop/darwin-xnu-build 2>/dev/null || true
  git fetch -q --depth 1 origin "$DXB_SHA" && git checkout -q FETCH_HEAD || die "取 dxb 失败（检查网络）"
fi
cd "$WORK/IOS-26-Hot"
[ -f "$WORK/dxb/build.sh" ] || die "dxb/build.sh 不存在"

say "3/6 给 dxb/build.sh 打三处补丁（与项目 CI 完全一致）"
python3 - "$WORK/dxb/build.sh" <<'PY'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text(); orig = s
s, n1 = re.subn(r"KDKROOT='(/Library/Developer/KDKs/[^']+)'", r'KDKROOT="${KDKROOT:-\1}"', s)
old = 'ARCHS="x86_64 arm64e" VALID_ARCHS="x86_64 arm64e"'
new = 'ARCHS="x86_64 arm64e arm64" VALID_ARCHS="x86_64 arm64e arm64"'
n2 = 1 if old in s else 0
s = s.replace(old, new, 1)
oldp = ('        for PATCH in "${PATCH_DIR}"/*.patch; do\n'
        '            if git apply --check "$PATCH" 2> /dev/null; then\n'
        '                running "Applying patch: ${PATCH}"\n'
        '                git apply "$PATCH"\n'
        '            fi\n'
        '        done')
newp = oldp + ('\n        SWEET_PATCH_DIR="${SWEET_PATCH_DIR:-${GITHUB_WORKSPACE:-$PWD/..}/xnu/patches-26}"\n'
               '        for SCRIPT in "${SWEET_PATCH_DIR}"/*.sh; do\n'
               '            [ -e "$SCRIPT" ] || continue\n'
               '            running "Running sweet stage script: ${SCRIPT}"\n'
               '            bash "${SCRIPT}"\n'
               '        done\n'
               '        for PATCH in "${SWEET_PATCH_DIR}"/*.patch; do\n'
               '            running "Applying sweet patch: ${PATCH}"\n'
               '            git apply --verbose "$PATCH"\n'
               '        done')
n3 = 1 if oldp in s else 0
s = s.replace(oldp, newp, 1)
if s != orig: p.write_text(s)
print(f"  KDKROOT 补丁 {n1} 处、ARCHS {n2} 处、patches 挂钩 {n3} 处")
assert n1 and n2 and n3, "打补丁失败：dxb/build.sh 结构可能已变"
PY
[ $? -eq 0 ] || die "dxb/build.sh 打补丁失败"

say "4/6 开始构建（首次 40–90 分钟，请勿关闭终端）"
cd "$WORK/dxb"
SWEET_PATCH_DIR="$WORK/IOS-26-Hot/xnu/patches-26" \
GITHUB_WORKSPACE="$WORK/IOS-26-Hot" \
timeout 10800 bash ./build.sh 2>&1 | tee "$WORK/build.log" | tail -60
rc=${PIPESTATUS[0]}
echo "  build.sh 退出码 $rc"

say "5/6 找内核产物"
FOUND=$(find "$WORK" -name "kernel.*.sweet" -o -name "kernel.sweet" 2>/dev/null | head -5)
if [ -n "$FOUND" ]; then
  echo "  ✓ 找到内核："; echo "$FOUND" | sed 's/^/    /'
  say "6/6 完成！请把下面这个文件发回给我（或拷贝到 /Users/你的用户名/Desktop）"
  echo "$FOUND" | head -1
  cp "$(echo "$FOUND" | head -1)" "$HOME/Desktop/kernel.sweet" 2>/dev/null && echo "  已同时复制到 ~/Desktop/kernel.sweet"
else
  say "6/6 没找到 kernel.*.sweet —— 请把 $WORK/build.log 的最后 100 行发给我"
  tail -100 "$WORK/build.log"
  exit 1
fi
