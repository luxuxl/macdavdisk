#!/bin/zsh
# webdav-mount: 把 WebDAV 文件夹挂成 macOS 磁盘（用户态 NFSv3，思路同 FUSE-T）。
#
# 核心就两个名字：
#   --remote-path   挂哪个 WebDAV 文件夹（内容）
#   --volume-path   挂到本地哪里（路径最后一段就是 Finder 磁盘名）
# 另加一个可选：
#   --server-name   侧栏"已连接服务器"显示名（默认 NAS，会写 /etc/hosts）
#
# 例：把 /迅雷下载 挂到 ~/folder1，磁盘名叫 folder1
#   sudo ./mount.sh --remote-path /迅雷下载 --volume-path ~/folder1

set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HERE/webdav-mount"

REMOTE_PATH="/"
VOLUME_PATH="$HOME/NAS"
SERVER_NAME="NAS"
URL="${DAVMOUNT_URL:-}"
USER="${DAVMOUNT_USER:-}"
PASS="${DAVMOUNT_PASS:-}"
EXTRA=""

# 凭据从环境变量读取；未设置则交互式输入，绝不写死在脚本里。
[[ -z "$URL" ]] && { echo -n "WebDAV URL: "; read URL; }
[[ -z "$USER" ]] && { echo -n "Username: "; read USER; }
[[ -z "$PASS" ]] && { echo -n "Password: "; read -s PASS; echo; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote-path|-r)  REMOTE_PATH="$2"; shift 2 ;;
    --volume-path|-v)  VOLUME_PATH="$2"; shift 2 ;;
    --server-name|-n)  SERVER_NAME="$2"; shift 2 ;;
    --url|-U)          URL="$2";          shift 2 ;;
    --user|-u)         USER="$2";         shift 2 ;;
    --pass|-p)         PASS="$2";         shift 2 ;;
    --no-hosts)        EXTRA="$EXTRA -no-hosts"; shift ;;
    *) EXTRA="$EXTRA $1"; shift ;;
  esac
done

# ~ 展开
[[ "$VOLUME_PATH" == "~"* ]] && VOLUME_PATH="$HOME${VOLUME_PATH:1}"
VOLUME_NAME="$(basename "$VOLUME_PATH")"

if [[ $EUID -ne 0 ]]; then
  echo "请用 sudo 运行：$0 $*" >&2
  exit 1
fi

# hosts（root 权限）
if [[ "$EXTRA" != *"-no-hosts"* ]]; then
  grep -qE "[[:space:]]${SERVER_NAME}$" /etc/hosts || echo "127.0.0.1	$SERVER_NAME" >> /etc/hosts
fi

"$BIN" -url "$URL" -user "$USER" -pass "$PASS" -insecure \
  -listen 127.0.0.1:52199 \
  -server-name "$SERVER_NAME" -remote-path "$REMOTE_PATH" -volume-path "$VOLUME_PATH" \
  $EXTRA &
# NFS 用 soft 挂载：断网时快速报错而非假死；webdav-mount 的写入先落本地缓存，
# 真正的上传由后台同步完成，不受 soft 的"放弃写"风险影响。
DPID=$!

for i in $(seq 1 20); do
  mount | grep -q "on $VOLUME_PATH " && break
  sleep 0.5
done
echo "webdav-mount 已启动 (PID $DPID)"
echo "  远端内容 : $REMOTE_PATH"
echo "  本地路径 : $VOLUME_PATH"
echo "  磁盘名   : $VOLUME_NAME"
echo "  侧栏名   : $SERVER_NAME"
echo "停止：sudo umount -f '$VOLUME_PATH'; kill $DPID"

wait $DPID || true
umount -f "$VOLUME_PATH" 2>/dev/null || true
