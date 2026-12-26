<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="web/static/img/row9/wordmark-dark.webp">
    <img src="web/static/img/row9/wordmark-light.webp" width="248" alt="Row 9">
  </picture>
</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="docker/readme.md">Docker 部署</a> ·
  <a href="frontend/README.md">Web 使用指南</a> ·
  <a href="#iphone-和-ipad">iPhone 和 iPad</a> ·
  <a href="#apple-tv">Apple TV</a> ·
  <a href="CHANGELOG.md">更新日志</a>
</p>

Row 9 是一款自托管的影视管理工具，基于 [NAStool v2.9.1](https://github.com/charmmmz/row9/tree/v2.9.1) 独立维护。你可以在网页、iPhone 或 iPad 上查片库、追剧、比较片源。选好版本后，Row 9 把任务交给下载器，再按你的规则整理文件。播放时可直接打开 Jellyfin 或 Emby。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/row9-desktop-home-dark.webp">
  <img src="docs/images/screenshots/row9-desktop-home.webp" width="100%" alt="Row 9 发现页的片库精选和最近入库">
</picture>

## 快速开始

下面的示例使用 Row 9 首个正式版 `5.0.0`。在空目录里运行命令，只有本机能访问，媒体目录暂不挂载。

```sh
mkdir -p row9-config
docker run -d --name row9 \
  -p 127.0.0.1:3000:3000 \
  -v "$PWD/row9-config:/config" \
  -e PUID="$(id -u)" -e PGID="$(id -g)" \
  -e NASTOOL_AUTO_UPDATE=false \
  ghcr.io/charmmmz/row9:5.0.0
```

1. 打开[登录页](http://127.0.0.1:3000/)，初始账号为 `admin`，密码为 `password`。开放局域网访问前请先改密码。
2. 登录后点头像，进入「管理与设置」配置 TMDB 和媒体服务器。在[片库](http://127.0.0.1:3000/library)点「同步片库」。
3. 在 NAS 上使用时，先[挂载下载目录和片库](docker/readme.md#创建容器)，再[配置下载器和订阅](docs/configuration.md)。

使用 CloudDrive 和第三方播放器时，支持该功能的新版服务端可以直接[扫描挂载目录并刮削资料](docs/configuration.md#clouddrive-挂载目录)。上面的 `5.0.0` 镜像尚未包含这项功能。

从经典版升级前请备份整个 `/config`，再按[迁移说明](docker/readme.md#迁移已有部署)更换镜像。Row 9 使用新版 Web，经典界面保留在旧镜像 `ghcr.io/charmmmz/nas-tools:4.0.0`。

使用 `ghcr.io/charmmmz/row9:latest` 跟随稳定版。开发版使用 `edge` 或 `sha-<12 位提交号>`。

## 追更与入库

在网页上按 `⌘K` 或 `Ctrl+K` 搜片名，查看已有版本、音轨和字幕。「追更」的周历和月历会标出已播的缺集。下载整季前，先核对哪些集已经入库，哪些正在下载。

下载确认页会列出目标路径和剩余空间。如果下载目录和片库在同一文件系统上，单部电影或单集可以用硬链接入库。遇到同名文件，Row 9 会保留原文件。整季包请选「仅下载」，完成后手动整理。

下载完成后，片库里还找不到这集？打开「动态」查看任务。「整理完成」表示文件已写入片库目录。等媒体服务器扫描到文件，Row 9 再同步并核对路径，确认后才会显示「已入库」。

## iPhone 和 iPad

[SwiftUI 客户端](ios/Row9)支持 iOS 17 和 iPadOS 17 及以上版本。自行构建时，请在 Xcode 中配置签名。

<p align="center">
  <img src="docs/images/screenshots/row9-phone-light.webp" alt="iPhone 登录页" width="30%">
  <img src="docs/images/screenshots/row9-phone-home-dark.webp" alt="iPhone 上的片库精选" width="30%">
  <img src="docs/images/screenshots/row9-phone-ticket.webp" alt="放映员 99 的电影票，第 9 排第 9 座" width="30%">
</p>

标志上穿蓝衬衫的猫叫 99，是 Row 9 的放映员。点一下登录页的山景，就能看到她的电影票，上面印着第 9 排第 9 座。想把她放到自己的导航页上，可以用这张[透明图标（720 × 720 PNG）](assets/row9.png)。

点开[「推荐分」](docs/images/screenshots/row9-phone-score.webp)，可以把库内版本和最多两个候选放在一起比较。以《星际穿越》为例，库里的 1080p 版带 DTS 5.1 音轨，占 12.6 GB。候选的 4K 版带 TrueHD Atmos 音轨，占 67.8 GB。

[iPad 界面](docs/images/screenshots/row9-pad-home.webp) · [构建说明](docs/ios-testflight.md) · [隐私说明](docs/ios-privacy.md)

## Apple TV

[Row 9 电视客户端](ios/Row9TV)支持 tvOS 17 及以上版本，目前可用 Xcode 自行构建。用遥控器搜索资源、比较版本、确认下载和查看入库进度。日历可直接进入单集。片库里选定文件后可以搜索字幕、另存并查看校准结果。已入库的作品还可在 Infuse 中打开，多版本由你在 Infuse 中选择。

## 版本沿革

我们保留了 2023 年 NAStool v2.9.1 的 RSS 订阅、自动下载、文件识别、重命名和硬链接功能。

| 版本 | 主要变化 |
| --- | --- |
| [3.0.1](CHANGELOG.md#301---2026-07-26) | 首次独立发布。新增原生 iOS 客户端、实时下载进度、Trakt 推荐、多来源评分和 Assrt 字幕，改进 Emby 同步。 |
| [3.1 系列](CHANGELOG.md#312---2026-07-28) | 重做 Web 导航、搜索和字幕页。推荐页可以续看、隐藏推荐或打开媒体服务器。 |
| [3.2.0](CHANGELOG.md#320---2026-07-29) | Web 和 iOS 共用推荐片单和反馈。iOS 可在本机显示实时活动，远程推送默认关闭。 |
| [4.0.0](CHANGELOG.md#400---2026-12-10) | Jellyfin 增删媒体时可触发同步。支持按音轨筛选、为 qBittorrent 新任务切换下载盘、限定整理目录和删除前核对硬链接。 |
| [5.0.0](CHANGELOG.md#500---2026-12-16) | 项目更名为 Row 9。新版 Web 和 iOS 支持版本比较、下载确认和个人动态。绑定 Jellyfin 或 Emby 用户后，观看记录和推荐按账号隔离。 |

## 开发

Flask 提供登录页、Vue 3 界面和 API。[GitHub Actions](https://github.com/charmmmz/row9/actions/workflows/build.yml) 构建 Linux amd64 和 arm64 [镜像](https://github.com/users/charmmmz/packages/container/package/row9)。

[源码运行](docs/configuration.md#源码运行) · [前端开发](frontend/README.md#本地开发) · [更新日志规范](docs/changelog-workflow.md)

## 致谢与许可

感谢 jxxghp 和 NAStool 的贡献者。感谢 [nevinee](https://github.com/devome) 完善 Docker 构建、[tbc0309](https://github.com/tbc0309) 适配群晖套件。

项目使用了 [Vue](https://github.com/vuejs/core)、[Lucide](https://github.com/lucide-icons/lucide)、[anitopy](https://github.com/igorcmoura/anitopy)、[tmdbv3api](https://github.com/AnthonyBloomer/tmdbv3api)、[python-plexapi](https://github.com/pkkid/python-plexapi)、[qbittorrent-api](https://github.com/rmartin16/qbittorrent-api) 和 [transmission-rpc](https://github.com/Trim21/transmission-rpc) 等开源项目。

Row 9 沿用 [GNU AGPL v3](LICENSE.md)。请仅处理你有权访问和管理的内容。
