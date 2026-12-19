# webdav-mount-mac

在 macOS 上把 WebDAV 挂载成一块磁盘。思路与 FUSE-T 相同：**用户态 NFSv3 服务器 + WebDAV 客户端**，通过 `mount_nfs` 挂到系统，不依赖内核扩展、不依赖 rclone。

```
WebDAV(HTTPS) --HTTP--> [webdav-mount] --NFSv3(127.0.0.1)--> mount_nfs --> 挂载点
```

## 特性

- **按需下载**：浏览/列目录/`ls`/`stat` 只读元数据，不下载内容；真正读取文件时才下载
- 占位文件显示真实大小和 mtime（稀疏文件，逻辑 size 正确、磁盘占用 0）
- 读写完整：新建、追加、重命名、删除均同步回 WebDAV；下载一次后走本地缓存
- 自定义 Finder 磁盘名和侧栏服务器名（通过 `/etc/hosts` 别名）
- 写入采用"本地缓存 + 1.5s 安静期后 PUT"，崩溃后可从 `.dirty` 标记恢复
- `soft` 挂载：断网快速报错不假死，重新打开自动重试

## 安装

**Homebrew**（推荐，Apple Silicon）：

```bash
brew tap luxuxl/tap
brew trust luxuxl/tap        # 新 tap 首次需信任
brew install webdav-mount-mac
```

**预编译二进制**（不用 Homebrew 的话）：

```bash
curl -sSL -o /tmp/webdav-mount.tar.gz \
  https://github.com/luxuxl/webdav-mount-mac/releases/download/v1.0.0/webdav-mount-1.0.0-arm64.tar.gz
tar -xzf /tmp/webdav-mount.tar.gz
sudo install -m 755 webdav-mount /usr/local/bin/
```

**从源码构建**（需要 Go 1.25+）：

```bash
git clone https://github.com/luxuxl/webdav-mount-mac.git
cd webdav-mount-mac && go build -o webdav-mount .
```

依赖库：`willscott/go-nfs`、`studio-b12/gowebdav`、`go-git/go-billy/v5`。运行时只需 `webdav-mount` 一个二进制（8.9 MB），无需 Go。

## 用法

用仓库自带的 `mount.sh`（处理 hosts、挂载、退出清理）。凭据从环境变量读，不写死在脚本里：

```bash
export DAVMOUNT_URL='https://你的NAS:5006/'
export DAVMOUNT_USER='用户名'
export DAVMOUNT_PASS='密码'
sudo --preserve-env=DAVMOUNT_URL,DAVMOUNT_USER,DAVMOUNT_PASS ./mount.sh \
  --remote-path '/迅雷下载' --volume-path /Volumes/迅雷下载
```

点开 `~/迅雷下载` 直接是远端该文件夹的内容。核心就两个参数：

| 参数 | 作用 |
|---|---|
| `--remote-path` | 挂哪个远端文件夹（最后一层成为卷根内容）|
| `--volume-path` | 挂到本地哪里；路径最后一段即 Finder 磁盘名 |
| `--server-name` | 可选，侧栏服务器名（默认 NAS，写 `/etc/hosts`）|

Finder 里的层级是网络卷固有的 `服务器 → 磁盘 → 文件`：
```
NAS:/
  └── 💽 迅雷下载          ← volume-path 最后一段
        └── Jane Eyre.epub / LINE/ / Turrit/ ...   ← remote-path 内容
```

卸载：
```bash
sudo umount -f ~/迅雷下载
# 然后 Ctrl-C 结束脚本
```

**不用脚本、手动挂载**：先给服务器名加 hosts 解析，再启动服务并挂载：

```bash
sudo sh -c 'echo "127.0.0.1 NAS" >> /etc/hosts'
./webdav-mount -url 'https://你的NAS:5006/' -user 用户名 -pass 密码 -insecure \
  -server-name NAS -remote-path '/迅雷下载' -volume-path /Volumes/迅雷下载 &
# 自动挂载由程序完成；也可手动：
sudo mount_nfs -o vers=3,tcp,port=52199,mountport=52199,nolocks,soft,timeo=50,retrans=3 \
  NAS:/ ~/迅雷下载
```

## 全部参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-url` | 无（必填）| WebDAV 地址 |
| `-user` / `-pass` | 无（必填）| 账号密码 |
| `-insecure` | false | 跳过 TLS 校验（自签证书需要）|
| `--remote-path` | `/` | 挂哪个远端文件夹作为卷根 |
| `--volume-path` | `/Volumes/NAS` | 本地挂载路径；最后一段即磁盘名 |
| `--server-name` | `NAS` | 侧栏服务器名（写 `/etc/hosts`）|
| `-no-hosts` | false | 不改 hosts（侧栏显示 localhost）|
| `-listen` | `127.0.0.1:52199` | NFS 监听地址 |
| `-cache` | `~/.webdav-mount/cache` | 本地镜像缓存目录 |
| `-debug` | false | 调试日志 |

旧参数 `-name` / `-remote` / `-volume-name` / `-mount` 仍作别名兼容。

## 已知限制

- 写入是延迟同步：写完本地可读，远端约 1.5s 后同步；发 SIGTERM 可触发强制同步
- 远端文件被**外部修改**后本地缓存不感知（单客户端场景无影响）
- 无并发冲突检测：多客户端同改一文件以最后 PUT 为准
- 缓存占用本地磁盘（约等于访问过的文件总量）
- 不支持符号链接（WebDAV 无标准符号链接语义）

## 测试情况

20+ 项压力测试通过：空文件、特殊字符文件名、深层目录、20MB/200MB 大文件、并发读写、
覆写/截断/随机写、kill -9 崩溃恢复、缓存外部删除自愈。

- 读取：冷读 6MB 约 0.42s（一次 GET），缓存命中 0.01s；对比 per-4KB Range 方案的 26.7s
- 稳定性：240 秒混合负载 RSS 恒定 7MB，无泄漏

测试中的 bug 已全部修复（覆写 I/O error、读触发上传、丢更新竞态、崩溃丢数据等）。

## TODO

- **登录启动参数**：增加一个参数（如 `--install-login` / `--login-start`），运行后自动配置登录自启（生成 LaunchDaemon plist 到 `/Library/LaunchDaemons/` 并加载），无需用户手动执行 `install-daemons.sh`。通过该参数即可开启"登录启动"，卸载时提供对应参数清理。

## 致谢

本项目由 Tencent Hunyuan Hy（AI 助手）协作开发与测试。
