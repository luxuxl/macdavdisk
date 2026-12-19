#!/bin/zsh
# 生成并安装 8 个 LaunchDaemon（每块盘一个），launchd 保活、崩溃自动重启。
PW=201314
FOLDERS=(Courses E-Books English Movies Music Pictures Resources 迅雷下载)
PORT=52199
LABEL_PREFIX=com.luxury.webdavmount

for d in ${FOLDERS}; do
  label="${LABEL_PREFIX}.${d// /-}"
  plist="/Library/LaunchDaemons/${label}.plist"
  cache="/tmp/wm-cache/$d"
  mp="/Volumes/$d"

  # 先卸载旧的合并 daemon（如果存在）
  printf '%s\n' "$PW" | sudo -S launchctl bootout system/com.luxury.webdav-mount 2>/dev/null
  printf '%s\n' "$PW" | sudo -S rm -f /Library/LaunchDaemons/com.luxury.webdav-mount.plist 2>/dev/null

  cat > "/tmp/${label}.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${label}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/opt/homebrew/bin/webdav-mount</string>
        <string>-url</string><string>https://luxury.new.tg:5006/</string>
        <string>-user</string><string>Luxury</string>
        <string>-pass</string><string>Luxury@2003</string>
        <string>-insecure</string>
        <string>-listen</string><string>127.0.0.1:${PORT}</string>
        <string>-server-name</string><string>NAS</string>
        <string>-remote-path</string><string>/${d}</string>
        <string>-volume-path</string><string>${mp}</string>
        <string>-cache</string><string>${cache}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/wm-${PORT}.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/wm-${PORT}.err</string>
</dict>
</plist>
EOF

  printf '%s\n' "$PW" | sudo -S cp "/tmp/${label}.plist" "$plist" 2>/dev/null
  printf '%s\n' "$PW" | sudo -S chown root:wheel "$plist" 2>/dev/null
  printf '%s\n' "$PW" | sudo -S chmod 644 "$plist" 2>/dev/null
  printf '%s\n' "$PW" | sudo -S launchctl bootout "system/${label}" 2>/dev/null
  printf '%s\n' "$PW" | sudo -S launchctl bootstrap system "$plist" 2>/dev/null
  echo "  安装并加载: ${label} (端口 ${PORT}, 卷 ${d})"
  PORT=$((PORT+1))
done

echo "=== 清理临时 plist ==="
rm -f /tmp/${LABEL_PREFIX}.*.plist 2>/dev/null
echo "  ✅"
