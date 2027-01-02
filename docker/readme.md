# 用 Docker 部署 Row 9

Row 9 的[容器镜像](https://github.com/users/charmmmz/packages/container/package/row9)已迁至 **`ghcr.io/charmmmz/row9`**。本文示例固定使用稳定版 `5.0.0`。

GitHub Actions 发布 Linux amd64 和 arm64 两种架构。镜像已经包含代码，请保持 `NASTOOL_AUTO_UPDATE=false`。

当前源码构建的主镜像使用 Alpine 3.25 和 Python 3.12。升级时保留原配置、数据库及媒体目录挂载，拉取含此变更的镜像并重新创建容器即可。若挂载了自行安装的 Python 包或原生程序，请先在新环境里重新安装或编译。

| 想部署的版本 | 选择的标签 |
| --- | --- |
| 稳定版 | `ghcr.io/charmmmz/row9:5.0.0`，或用 `ghcr.io/charmmmz/row9:latest` 跟随最新稳定版 |
| 经典界面 | `ghcr.io/charmmmz/nas-tools:4.0.0` |
| 开发版 | `edge` 随 `main` 更新，或用 `sha-<12 位提交号>` 固定一次构建 |
| 测试分支 | `dev` 构建使用 `beta` 和 `sha-<12 位提交号>-beta` |

只有与 `version.py` 匹配的正式 `v*` 标签才会发布对应的版本镜像并更新 `latest`。

从仓库根目录自行构建时，正式版和开发版使用 `docker build -f docker/Dockerfile .`，测试版使用 `docker build -f docker/Dockerfile --build-arg NASTOOL_VERSION=custom-beta .`。两个命令都只在本地构建，默认的 `NASTOOL_VERSION` 为 `custom`。

GitHub Actions 在原生 amd64 和 arm64 环境中并行构建。MediaInfo 按架构和编译配方单独缓存，版本、校验值、编译参数或基础镜像声明改变，以及缓存失效时会重新编译。应用和依赖的 Docker 缓存按架构隔离。两种架构都构建成功后才发布合并镜像。手动运行工作流或提交拉取请求只验证镜像，不更新仓库标签。

### 字幕校准

当前源码构建的镜像包含 [LAPSE 2.6.0](https://github.com/Schwponaco-org/lapse/releases/tag/v2.6.0) 和本地语音检测模型。构建时按目标架构校验官方 musl 安装包，运行时无需下载模型、增加端口或部署其他容器。可在容器内执行 `lapse --version` 和 `lapse --vad` 检查版本和语音检测器，随镜像提供的检测器应显示 `silero`。

用 [字幕管理](../docs/subtitle-management.md) 校准时，Row 9 需要能读取视频和外挂字幕，并在同一媒体目录内创建文件和硬链接。每次处理一个任务，最多同时受理 32 个，单次分析最长 30 分钟。只为需要调整且结果可靠的字幕另存校时版，再通知 Jellyfin 或 Emby 刷新对应电影或单集。原视频、内嵌字幕和原外挂都保留。

任务完成后，状态缓存在 `/config/cache/subtitle-sync.sqlite3`。视频、原字幕或校时版变更后可重新校准。容器重启会中断尚未完成的任务，重新打开字幕管理核对后可再次提交。

## 迁移已有部署

- 使用开发版时，将 `image` 从 `ghcr.io/charmmmz/nas-tools:edge` 改为 `ghcr.io/charmmmz/row9:edge`。先拉取新镜像，备份 `/config`，再[只重建这个服务](#更新与回退)。如果配置了 `pull_policy: never`，请先在部署主机运行 `docker pull ghcr.io/charmmmz/row9:edge`。
- 从经典版升级时，先备份整个 `/config`，再将原服务的 `image` 改为 `ghcr.io/charmmmz/row9:5.0.0` 并[重建服务](#更新与回退)。新版移除了经典后台，升级后请重新核对反向代理和各账号的媒体用户绑定。
- 旧镜像保留用于回退，旧地址的 `edge` 不再更新。需要旧的固定提交镜像时，请保留完整旧地址。镜像名变化不需要改 Compose 服务名、容器名、端口、网络、挂载、`NASTOOL_*` 环境变量或容器内的 `/nas-tools` 路径。

## Web 界面

访问 `/` 登录后打开账号设置的首页。也可以直接打开 `/library`、`/activity/issues` 或 `/downloads`，登录后会回到相应页面。Flask 提供 Web 界面、静态资源和 API，无需增加端口。升级后请重新收藏页面，旧的 `/ui/#/…` 和 `/?next=…` 链接不再支持。

如果自行挂载整个 `web/` 或静态资源目录，请确保资源和后端来自同一版本，以免覆盖镜像里的新版页面。

### 探索页缓存

配置 TMDB 后，Row 9 每天按服务器时区在 04:10 刷新电影和剧集的今日、本周趋势，以及最近访问过的流媒体、院线等榜单首页，并预取海报和横版预览图。白天有人浏览时，今日趋势满 6 小时可再次更新，其他榜单按 24 小时更新。上游暂时不可用时，最多沿用 7 天内成功取得的榜单。

Web 和 iOS 通过同一个 Row 9 实例复用公开图片。列表优先用 780 像素宽的横版图，详情保留高清图。Trakt 个人推荐只在打开时请求，后台按作品编号补图。个人片单、观看进度、订阅状态和 Jellyfin、Emby 的私有图片不会写入这份共享缓存。

缓存保存在 `/config/cache/tmdb.sqlite3`，有效内容合计上限 256 MiB，单项最多 7 天。SQLite 会复用已释放的空间，文件大小可能略高于内容上限。无需新增挂载，停服后可删除该缓存文件，后续访问会重新生成。

### 可选的多语言片库搜索

仅在已接入 Jellyfin 且插件维护多语言索引时启用。NAStool 使用现有索引，不执行建索引、写文档或更改匹配设置的管理操作。使用其他媒体服务器或没有配置搜索引擎时仍从同步片库查找。反向代理需将 `/api/v1/search/films` 转发给 NAStool，并保留会话和移动端的 Authorization 请求头。

1. 让两个容器通过内部网络互通。使用两个 Compose 项目时可创建共享网络 `docker network create --internal media-search`，在两个项目的顶层 `networks` 下声明 `media-search: {external: true}`。只将 NAStool、Meilisearch 加入该网络，同时保留各自原有的网络。无需向宿主机或公网发布 7700 端口。
2. 为 NAStool 新建专用密钥，仅允许对指定 Jellyfin 索引执行 `search`。在新版 Web 的「管理与设置 → 片库搜索引擎」中填写内部服务地址（例如 `http://meilisearch:7700`）、实际索引名称及专用密钥。测试成功后保存，配置会写入与 `config.yaml` 同目录的 `library-search.json`，仅文件属主可读写。持久化并保护此目录及其备份。
3. 用一部已同步的电影和一部剧集核对中文、英文和原名。插件需支持以 `guid` 关联 Jellyfin 条目，并已将 `name`、`sortName`、`originalTitle` 和 `localizedSearchTitles` 设为可搜索字段。超出单次上限时，服务端按类型、父目录拆分搜索。无法取全时会提示结果不完整。
4. 要停用时，将引擎改回「本地搜索」并保存。彻底移除时再撤销专用密钥，移除两个服务对该网络的引用。使用新版本前的镜像时，已有搜索配置文件会被忽略。

### 反向代理

请从域名根路径将整个站点转发到同一实例，保留请求方法、查询参数、会话 Cookie 和上游状态码。登录使用 `/login` 的 GET 和 POST 请求。页面刷新由 Flask 处理，代理无需把请求改写到首页或 index.html。请让 `/api/`、`/static/` 及未知路径直接返回上游响应。

使用 Nginx Proxy Manager 时，移除把 `/` 重定向至 `/ui/` 的规则，包括 `$nastool_entry`、`$nastool_home` 和来源页判断。保留 HTTPS 和端口映射。验证登录、退出以及直接刷新 `/library` 和 `/activity/issues`。若登录后页面返回 503 且提示资源不完整，请检查是否挂载了过期的静态目录。

## 创建容器

### Docker Compose

复制 [compose.yml](compose.yml) 到 NAS 上的独立目录，按实际环境调整以下设置。

1. 示例固定使用 `ghcr.io/charmmmz/row9:5.0.0`。如需其他版本，请按上表选择镜像。
2. 将 `./config` 指向专用的持久化配置目录。启动脚本会调整该目录的文件所有者，请勿把媒体目录或其他应用的配置映射到 `/config`。
3. 用实际媒体目录替换占位路径。要使用硬链接，请挂载下载目录和媒体库的共同父目录，例如 `/srv/media:/data`。将 `PUID` 和 `PGID` 设为拥有相应权限的用户和组。
4. 示例向宿主机发布 3000 端口。首次配置时限制在可信网络内，先修改管理员密码，再配置远程访问。

```sh
docker compose -f compose.yml up -d
```

### 豆瓣扫码连接

更新到包含此功能的 Row 9 镜像，沿用原有的 `/config` 挂载即可。Web 和 iOS 共用[个人豆瓣连接](../docs/configuration.md#观影票根和豆瓣评分)。每次扫码或确认同步时，Row 9 按需启动镜像内置的 Chromium，操作结束时关闭。无需额外容器、端口映射或公网 IP。扫码最长等待约 150 秒，同一时间处理一项操作。请通过可信的 HTTPS 地址访问 Row 9。

主机需要启用 [Linux Landlock](https://docs.kernel.org/userspace-api/landlock.html) 并支持 ABI 4 或更高版本。浏览器子进程以非 root 身份运行，禁止提权。文件访问仅放行必要的系统资源、当前账号的浏览器资料和本次临时目录。浏览器的出站 TCP 连接限于 443 端口。该模式使用内核访问限制，未启用 Chromium 自带的命名空间沙箱。隔离失败时不会启动未受限的浏览器，仍可保存票根和手动评分。无需授予特权模式或放宽媒体目录权限。

主服务以 root 运行时，浏览器使用 UID/GID 65532。主服务使用非 root 身份时，请同时指定非 root 的 `PUID` 和 `PGID`，子进程沿用该身份并额外受 Landlock 限制。持久资料按观看账号分开存放在 `/config/.row9-douban/`。请保护该目录及其备份，不要递归更改其权限。重启保留连接，断开连接会删除对应资料。要禁用扫码和同步，请先断开连接，再设置 `ROW9_DOUBAN_ENABLED=false` 并重建容器。

### Docker CLI

以下示例只允许本机访问。请先将 `/srv/media` 换成自己的媒体目录，并使用拥有读写权限的账号。已用 Compose 部署的实例无需再运行这条命令。

```sh
mkdir -p row9-config
docker run -d --name row9 --restart unless-stopped \
  -p 127.0.0.1:3000:3000 \
  -v "$PWD/row9-config:/config" \
  -v /srv/media:/data \
  -e PUID="$(id -u)" -e PGID="$(id -g)" -e UMASK=022 \
  -e NASTOOL_AUTO_UPDATE=false \
  ghcr.io/charmmmz/row9:5.0.0
```

全新配置的初始账号是 `admin`，密码是 `password`。在浏览器访问 `http://主机地址:3000/`，登录后按[配置指南](../docs/configuration.md)接入媒体服务器和下载器。

### Rclone 与 S3

向 S3 兼容存储传输文件时，使用镜像自带的 Rclone。为容器配置名为 `NASTOOL` 的
[S3 连接](https://rclone.org/s3/)，用 `rclone lsd NASTOOL:桶名` 验证连通性，再在基础设置或
目录同步规则中选择 Rclone 复制或移动。目的目录以桶名称开头，例如 `/media/movies` 中的桶名是 `media`。

## iPhone 与 iPad 局域网发现

1. 在新版 Web「管理与设置 → 服务器访问」填写服务器名称。可选的「外网访问地址」与通知链接共用 `app.domain`，请填内外网都可访问的 HTTPS 服务根地址，例如 `https://row9.example.com:8443`，不要附加页面路径。留空时仅广播局域网地址。
2. 在可信网络中开启「允许局域网发现」并保存。默认关闭。开启后，同一网络可通过 Bonjour（`_row9._tcp`）看到服务器名、服务标识、局域网地址和有效的外网地址。反向代理需放行只返回服务标识的 `GET /api/web/discovery`，片库和设置仍需登录。
3. iPhone 或 iPad 首次打开登录页时允许访问本地网络，选择「附近的 Row 9」中的服务器。App 会先核对 HTTPS 地址返回的服务标识。核对失败时可自行选择局域网地址。使用 HTTP 前请确认网络可信，密码会通过未加密的连接发送。

发现依赖局域网 IPv4 和 mDNS 多播（UDP 5353）。Compose 示例的桥接网络通常只在容器网络内广播，映射 Web 端口不会转发多播。可直接在 App 中手动填写外网地址。需要自动发现时，可让容器接入有独立局域网地址的网络，或在 Linux 上采用主机网络并移除 `ports` 映射。调整前检查端口冲突、反代目标和其他容器的互连。无需向公网开放 5353。

开启发现后，配置目录中的 \`row9-discovery.id\` 用于保持局域网主机名稳定。迁移同一台服务器时保留它，复制配置来启动另一台独立服务器时请排除此文件。

登录后可在设置中选择「切换服务器」。要删除本机记录，在登录页的「已保存的服务器」中进入管理，可单独清除凭证或忘记整台服务器。

## iOS Live Activity / APNs 推送配置

服务端和 App 升级后，请打开 App 完成当前账号的设备注册。此前未绑定账号的旧记录不会收到影片详情。
原 `completion_notifications_enabled` 开关对应「可观看与任务提醒」，`live_activity_updates_enabled` 控制锁屏远程更新。
两项设置沿用原值。普通通知从当前账号有权查看的「动态」中读取，首次注册不补发历史记录。
入库任务需下载完整且媒体库核对对应文件后才提醒，「仅下载」在下载完成时提醒。没有关联动态的下载不会广播给其他设备。
长按通知可查看剧照，无法加载图片时保留文字。App 和扩展的签名要求见 [iOS 构建说明](../docs/ios-testflight.md#应用标识)。

新版 App 使用 `com.charm.row9`。如果已为旧版显式配置推送，请同步更新 `MobilePush.bundle_id` 或 `NASTOOL_MOBILE_PUSH_BUNDLE_ID`，并确认 APNs 密钥允许新主题。TestFlight 使用 `production`。安装新 App 后重新登录并允许通知，新旧应用的设备令牌不可互换。

如需让 NAS 后端持续推送 iOS Live Activity 下载进度，需要在 Apple Developer 后台创建 APNs Auth Key，并把下载到的 `AuthKey_XXXXXXXXXX.p8` 放到 `compose.yml` 同目录，然后启用 [Compose 示例](compose.yml) 中的推送环境变量、服务级 secrets 和顶层 secrets。

- `NASTOOL_MOBILE_PUSH_TEAM_ID`：Apple Developer Team ID。
- `NASTOOL_MOBILE_PUSH_KEY_ID`：APNs Auth Key 的 Key ID。
- `NASTOOL_MOBILE_PUSH_BUNDLE_ID`：iOS App Bundle ID，当前为 `com.charm.row9`。
- `NASTOOL_MOBILE_PUSH_ENVIRONMENT`：Xcode 直接部署的 Debug 包使用 `development`；TestFlight/App Store/Release 包使用 `production`。
- `NASTOOL_MOBILE_PUSH_PRIVATE_KEY_FILE`：容器内 `.p8` 密钥文件路径，推荐使用 `/run/secrets/nastool_apns_auth_key`。
- `NASTOOL_MOBILE_PUSH_POLL_INTERVAL_SECONDS`：NAS 查询下载进度并推送 Live Activity 的间隔，默认 `15` 秒。

环境变量会覆盖数据库里的 `MobilePush` 设置，因此重新部署镜像或重建容器后不需要再进容器手动写配置。修改这些变量后建议重建/重启容器，让定时推送任务按新配置启动。

## 更新与回退

1. 记录正在运行的镜像标签及摘要。停服备份完整的 `/config`，包括配置和数据库。升级时保留原有挂载。
2. 在 Compose 目录执行下列命令。使用 NAS 管理界面时，在对应项目中拉取镜像并重新创建 Row 9 服务。

   ```sh
   docker compose -f compose.yml pull nas-tools
   docker compose -f compose.yml up -d --no-deps nas-tools
   ```

3. 登录后检查片库和下载器。从旧版切到新版时，请为成员重新[绑定媒体账号](../frontend/README.md#观看与推荐)，并在片库手动同步一次。使用过个人首页的账号无需重新设置。
4. 需要回退服务端时，停服后配套恢复旧镜像和同一时点的配置、数据库。旧版本没有新版的个人数据隔离，请先限制为管理员访问。

## 文件权限与硬链接

在宿主机以媒体文件所有者身份运行 `id -u` 和 `id -g` 获取 UID、GID。下载器、Row 9 和媒体服务器需要对相应目录具备权限。示例中的 `PUID=0` 和 `PGID=0` 表示 root，请优先使用拥有所需权限的普通用户。可以用 `UMASK` 设置新文件的权限掩码。

下图由 imogel 提供，示意如何挂载共同父目录。

![硬链接目录挂载示例](volume.png)
