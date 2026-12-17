# macdavdisk

在 macOS 上把 WebDAV 挂载为磁盘（用户态 NFSv3 服务器 + WebDAV 客户端，思路同 FUSE-T）。

在 macOS 上把 WebDAV 挂载成磁盘，思路与 FUSE-T 相同：**用户态 NFSv3 服务器 + WebDAV 客户端**，通过 `mount_nfs` 挂到系统，不依赖内核扩展、不依赖 rclone。

```
WebDAV(HTTPS) --HTTP--> [davmount] --NFSv3(127.0.0.1)--> mount_nfs --/--> 挂载点
```

## 状态：读写可用 + 按需下载（已实测）

- ✅ **按需下载（on-demand）**：浏览/列目录/`ls -l`/`stat` 只读元数据，**不下载文件内容**；只有真正读取（`cat`/双击打开）时才下载
- ✅ 占位文件显示**真实大小和 mtime**（稀疏文件，逻辑 size 正确、磁盘占用为 0）
- ✅ 下载一次后缓存到本地，之后读取走本地
- ✅ 新建、写入、追加、重命名、删除，均同步回 WebDAV
- ✅ 自定义 Finder 显示名（通过 /etc/hosts 别名）
- ⚠️ 写入采用"本地缓存 + 安静期 1.5s 后 PUT"策略：写完稍等一两秒再断网，确保同步完成

### 按需下载实测（/迅雷下载，含 525KB 的 epub）

| 操作 | fetchFile 次数 | 缓存占用 | 文件大小显示 |
|---|---|---|---|
| 启动 | 0 | 0B | — |
| `ls -l` 列目录 | **0** | **0B** | 525524（真实值）|
| `stat` 看属性 | **0** | **0B** | 525524 |
| `cat` 读取 | **1** | 516K | 读到 525524 字节，与远端字节一致 |
| 再次 `cat` | **1**（不变）| 516K | 走本地缓存 |

## 压力测试与修复记录（2026-12-17）

对程序做了 20+ 项压力测试（空文件、特殊字符、深层目录、大文件、并发、竞态、
网络中断、长时间稳定性），发现并修复以下 bug：

| Bug | 现象 | 修复 |
|---|---|---|
| 覆写 I/O error | `echo >` 覆写已存在文件报 I/O error | go-nfs CREATE 传 `O_EXCL`；OpenFile 中 mask 掉 |
| `cp` fchmod error | `cp` 文件报 `fchmod failed` | 实现 billy.Change 接口（Chmod/Lchown/Chtimes）|
| 读触发上传 | 纯读取竟触发整文件 PUT（浪费流量、可能覆盖远端改动）| 修 O_EXCL 时误把 O_RDONLY 变 O_CREATE，改用 origFlag 判定读写 |
| push 丢更新竞态 | PUT 期间再改文件，新改动丢失 | 上传前快照 dirty 时间，仅未变才清除 |
| Stat 占位 size=0 | 直接访问未列目录文件显示 0 字节 | 稀疏文件 Truncate 到真实 size |
| fillRange 并发等待 | 并发读同一文件，等待者读到空占位 | 等待者也重新打开 fd |
| 大文件整读内存 | 100MB 文件占 100MB+ 内存 | 改用 ReadStream 流式下载 |
| 崩溃残留 .davtmp | 强制杀死后残留半成品临时文件 | 启动时清理所有 .davtmp |

### 稳定性测试结果

- 长时间混合负载 240 秒：RSS 全程 **7MB 恒定**（无泄漏），线程数 6，进程存活
- 断网期间 `ls` 不卡（0.00s，靠本地缓存）
- 断网期间写入：恢复后能正确同步到远端
- 挂载用 `soft,timeo=50,retrans=3`：断网时快速报错（约 15 秒）而非假死；重新打开会触发 `fillRange` 重试下载。davmount 的 NFS WRITE 只写本地缓存，真正的上传是后台异步 PUT，因此不受 soft"放弃写"风险影响。

### 断网恢复测试（故障注入，200MB 文件）

系统级防火墙（pf）在此机器无法拦截流量，改用应用层故障注入：程序加 `-fault-file` 参数，
该文件存在时所有新的 WebDAV 请求立即失败。测试结果：

| 阶段 | 结果 |
|---|---|
| 下载中途注入故障 | 已建立的 HTTP 流继续完成（200MB 全部下完）|
| 故障期间 `ls` | 0.31s，靠本地缓存不卡 |
| 恢复后读取 | 完整 209715200 字节 |
| 重新打开 | 走本地缓存，0.11s |
| 程序存活 / 残留 .davtmp | ✅ 存活 / 无残留 |

结论：断网时"新操作失败、已开始的下载继续"，恢复后重开可正常读取；进程稳定。
`-fault-file` 仅供测试，正常使用不传。

## 第四轮压力测试（边界 + 破坏性）

10 项边界测试全过：truncate 缩短、Seek 随机写、200 字符超长文件名、空目录建删、
目录重命名、文件/目录冲突拒绝、20 次快速创建删除循环、反复覆写、500 次 stat（0.53s）、
多进程并发 append（9 行全到）。

发现并修复的严重 bug：
- **kill -9 崩溃丢数据**：写入后安静期内强杀，dirty 状态只在内存 → 重启后远端丢失。
  修复：dirty 状态持久化为 `.dirty` sidecar 文件，启动时扫描重建，同步成功后删除。
  实测：写入→强杀→重启，远端自动收到数据 ✅
- 缓存文件被外部删除后，读取能从远端重新下载恢复 ✅

已知限制（设计取舍，非 bug）：
- 远端文件被**外部修改**后，本地缓存不感知（单客户端场景无影响）
- 两个 davmount 实例同时写同一文件：后写覆盖先写，无冲突检测；极端情况会 hang

### 验证 dump
RSS 全程 7MB（240s 无泄漏）；kill -9 后 dirty 恢复；缓存外部删除自愈。

### 读取性能（6.2MB 视频，公网 RTT ~37ms）

| 方式 | 耗时 | 说明 |
|---|---|---|
| curl 直连 WebDAV | 0.28s | ~22 MB/s 基线 |
| 挂载点首次读取 | **0.42s** | 一次 GET 整文件下载（~15 MB/s）|
| 挂载点再次读取 | 0.01s | 本地缓存 |
| （旧版 per-4KB Range）| 26.7s | ❌ 1544 次 HTTP 请求叠加 RTT，已废弃 |

> 关键：首次读取一次性整文件下载，不能按 4KB 分块发 Range 请求——那样每个 NFS READ 一次 HTTP 往返，会被 RTT 拖垮。瀏覽阶段仍零下载。

## 安装

### 方式一：下载预编译二进制（推荐，Apple Silicon）

从 [Releases](https://github.com/luxuxl/macdavdisk/releases/latest) 下载 `davmount-arm64`：

```bash
curl -sSL -o /usr/local/bin/davmount \
  https://github.com/luxuxl/macdavdisk/releases/download/v1.0.0/davmount-arm64
chmod +x /usr/local/bin/davmount
```

或从源码构建（需要 Go 1.25+）：

```bash
git clone https://github.com/luxuxl/macdavdisk.git
cd macdavdisk
go build -o davmount .
```

### 方式二：配合启动脚本

仓库里的 `mount.sh` 会处理 `/etc/hosts`、挂载和退出清理，凭据从环境变量读取：

```bash
export DAVMOUNT_URL='https://你的NAS:5006/'
export DAVMOUNT_USER='用户名'
export DAVMOUNT_PASS='密码'
sudo --preserve-env=DAVMOUNT_URL,DAVMOUNT_USER,DAVMOUNT_PASS ./mount.sh \
  --volume-path ~/NAS
```

（`mount.sh` 用的是脚本同目录的 `davmount`，若把二进制装到 `/usr/local/bin`，可直接用命令行调用，见下方"直接用二进制"。）

运行时只需要 `davmount` 一个二进制（8.9 MB），无需 Go。

## 依赖

开源库：
- `github.com/willscott/go-nfs` — 用户态 NFSv3 服务器
- `github.com/studio-b12/gowebdav` — WebDAV 客户端
- `github.com/go-git/go-billy/v5` — 文件系统接口

## 快速使用（推荐）

```bash
cd ~/macdavdisk
chmod +x mount.sh
sudo ./mount.sh --volume-path ~/NAS
```

脚本会自动：
1. 以 root 往 `/etc/hosts` 加 `127.0.0.1 NAS`（这样 Finder 侧栏显示 `NAS`）
2. 启动 davmount 并挂载到 `~/NAS`
3. 退出时清理挂载

停止：
```bash
sudo umount -f ~/NAS
# 然后 Ctrl-C 结束脚本，或 kill 对应 davmount 进程
```

## 只挂载某个子文件夹（把子目录作为卷根）

`-r` 指定远端子路径，点开卷就直接是该文件夹里的内容，不会先看到 14 个共享列表。
三个名字统一成"迅雷下载"，侧栏、磁盘名、内容一致：

```bash
sudo ./mount.sh --server-name 迅雷下载 --volume-path ~/迅雷下载 --remote-path '/迅雷下载'
```

点开 `~/迅雷下载` 直接看到 `Jane Eyre.epub`、`LINE/`、`Turrit/` 等，而不是外层的
`code/`、`Photos/`、`Music/` 共享目录。中文路径已实测可用（URL 编码已处理）。

其他例子：只挂照片、只挂某个项目目录
```bash
sudo ./mount.sh --volume-path ~/Photos       --remote-path '/Photos'
sudo ./mount.sh --volume-path ~/项目代码     --remote-path '/code/python_project'
```

## 直接用二进制（手动挂载）

```bash
# 1) 自定义名需要先能解析（root）：
sudo sh -c 'echo "127.0.0.1	NAS" >> /etc/hosts'

# 2) 启动服务（普通用户即可；-mount 省略则自己手动挂）
./davmount -url 'https://your-nas.example.com:5006/' \
  -user 'YOUR_USER' -pass 'YOUR_PASSWORD' -insecure \
  -name NAS -remote / -listen 127.0.0.1:52199 &

# 3) 挂载（root）
sudo mkdir -p ~/NAS
sudo mount_nfs -o vers=3,tcp,port=52199,mountport=52199,nolocks,soft,timeo=50,retrans=3 \
  NAS:/ ~/NAS
```

卸载：
```bash
sudo umount -f ~/NAS
pkill -f './davmount'
```

## 两个名字就够了（核心用法）

本质就一句话：**把 `--remote-path` 的内容，挂到 `--volume-path` 这个本地路径，路径最后一段就是 Finder 磁盘名。**

| 参数 | 作用 | 例 |
|---|---|---|
| `--remote-path` | 挂哪个 WebDAV 文件夹（内容来源） | `/迅雷下载` |
| `--volume-path` | 挂到本地哪里（最后一段=磁盘名） | `~/folder1` → 磁盘名 `folder1` |
| `--server-name` | 可选：侧栏"已连接服务器"显示名（默认 NAS，写 /etc/hosts） | `NAS` |

例——把 `/迅雷下载` 挂到 `~/folder1`，点开 `folder1` 直接是迅雷下载里的文件：
```bash
sudo ./mount.sh --remote-path /迅雷下载 --volume-path ~/folder1
```

Finder 层级（`服务器 → 磁盘 → 文件` 是网络卷固有结构）：
```
侧栏: NAS:/
        └── 💽 folder1        ← volume-path 的最后一段
              └── Jane Eyre.epub / LINE/ / Turrit/ ...   ← remote-path 的内容
```

`--volume-path` 一个参数同时决定"挂在哪"和"叫什么"，不需要单独的 mount-point。

## 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-url` | （无，必填）| WebDAV 地址，例如 `https://nas.example.com:5006/` |
| `-user` / `-pass` | — | 账号密码（必填） |
| `-insecure` | false | 跳过 TLS 证书校验（自签证书需要） |
| `--remote-path` | `/` | 挂哪个远端文件夹作为磁盘根 |
| `--volume-path` | `~/NAS` | 本地挂载路径；最后一段即 Finder 磁盘名 |
| `--server-name` | `NAS` | 侧栏服务器名（写 /etc/hosts） |
| `-no-hosts` | false | 不改 hosts（侧栏显示 localhost） |
| `-listen` | `127.0.0.1:52199` | NFS 监听地址 |
| `-cache` | `~/.davmount/cache` | 本地镜像缓存目录 |
| `-debug` | false | 调试日志 |

> 旧参数 `-name` / `-remote` / `-volume-name` / `-mount` 仍作为别名兼容，但推荐用上面三个长名字。

## 工作目录

- 二进制：`~/macdavdisk/davmount`
- 源码：`~/macdavdisk/main.go`
- 启动脚本：`~/macdavdisk/mount.sh`
- 本地缓存：`~/.davmount/cache`（可删，下次自动重建）
- 日志：stdout（脚本里可重定向）

## 已知限制

- 写入是"延迟同步"，不是直写：写完立刻读本地是对的，但远端要等 ~1.5s 安静期。强制同步：给进程发 SIGTERM 会触发 `syncAll()` 再退出。
- 没有并发冲突检测：多客户端同时改同一文件以最后一次 PUT 为准。
- 缓存目录会占用本地磁盘（等于访问过的文件总量）。
- 符号链接不支持（WebDAV 本身没有标准符号链接语义）。
