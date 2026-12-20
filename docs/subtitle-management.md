# 字幕管理与下载

iPhone 和 iPad 从影片详情的「版本与文件」进入。服务端与 Web 共用[字幕处理逻辑](../web/backend/subtitles.py)，负责核对视频、查询 Assrt、检查压缩包和写入文件。客户端只选择文件，不接收供应商凭据，也不指定服务器路径。

[SubtitleStore](../ios/Row9/Row9App/Features/Subtitles/SubtitleStore.swift) 管理目标文件、筛选、候选、确认和保存状态。[SubtitleManager](../ios/Row9/Row9App/Features/Subtitles/SubtitleManager.swift) 负责 iPhone 和 iPad 的界面。后续 tvOS 可复用前者，单独实现遥控器焦点与返回操作。

## 找出缺中文字幕的文件

在 iPhone 或 iPad 打开「片库 → 筛选 → 中文字幕」，选「无」可查找已确认缺中文字幕的文件。选择「有」查看已有中文的版本。「全部」也包含尚未探测和语言未知的文件。

筛选结果按作品合并。点开作品后直接进入「版本与文件」，剧集优先打开匹配的季和集。分辨率、动态范围、无损环绕声和字幕必须在同一份文件上同时匹配。只有一份文件匹配且身份明确时自动选中。若有多份、信息不全或文件已经变化，先核对分集、版本、文件名和大小再选择。

当 `unifiedSearch` 和 `streamSpecs` 同时可用时，App 调用 `GET /api/v1/search/films?scope=library`，分别传 `subtitles=yes` 或 `subtitles=no`，选「全部」时省略这个参数。旧服务端保留普通浏览。片库索引可能晚于实际文件更新，打开「字幕管理」会重新核对磁盘上的外挂，已有中文字幕时优先展示已有文件。

## 选定文件

下列路径都相对于 `/api/v1/mobile/companion/`，通过个人账号登录。读取 `GET capabilities`，仅在 `subtitleManagement` 为真且能核对文件时显示入口。旧服务端继续展示原有轨道资料。

通过 `GET films/{kind}/{mid}/library` 读取馆藏。剧集用查询参数 `season` 指定季号，`mid` 为 `local` 时必须用 `item` 指定片库条目。选定电影的 `versions` 或指定季的 `episodes[集号]` 中的一份文件后，四步字幕请求都使用同一组字段。

| 字段 | 取值 |
| --- | --- |
| `kind`、`mid` | `MOV` 或 `TV`，以及 TMDB 数字编号字符串。未识别时用 `local`。 |
| `item`、`key` | 所选版本自己的 `item_id` 和 `file_key`。同一影片在多个片库有副本时，影片级编号可能为空。 |
| `season`、`episode` | 电影均为整数 0，剧集使用当前季号和集号。 |

列表只提供作品和匹配提示。剧集使用 `season` 和 `spec_episode` 定位分集，再用实时版本的 `chinese`、`resolution`、`effect` 和 `lossless_surround` 核对条件。字幕状态为 `null` 或缺失时不能判为「无」。更换文件或分集后重新开始。列表下标会随媒体服务器的排序改变，不能用来恢复下载确认。

## 操作顺序

四步均通过 `POST library/subtitles/{操作}` 发送 JSON。只在用户主动搜索后访问 Assrt。使用 `GET library/subtitle-preferences` 读取当前账号的语言与同名处理偏好。

| 操作 | 附加字段 | 界面行为 |
| --- | --- | --- |
| `list` | 无 | 返回合并后的 `tracks` 和中文字幕状态 `chinese`。若 `known` 为假，空列表表示未能核实。若 `reason` 非空，显示原因并关闭搜索。 |
| `search` | 无 | 展示 `results` 并按语言、格式筛选。片源匹配只表示发布名中的规格相符。 |
| `preview` | 所选结果的 `candidate` | 查看 `options` 中适用的字幕文件和预定保存名。这一步不写入视频目录。 |
| `save` | 所选选项的 `ticket`、`mode`、`confirmed` | 另存用 `copy` 和 `false`。仅在 `can_replace` 为真且用户再次确认同一文件后，使用 `replace` 和 `true`。跳过时不发送请求。 |

搜索和另存需要「我的媒体库」和「下载管理」，替换还需要「媒体整理」。候选和保存凭证各自有效 5 分钟，绑定登录会话及视频文件。若已过期或文件变化，重新查找并核对。保存后重新读取列表，只更新目标文件。遇到超时先核对列表，不自动重试写入。

外挂轨道的 `indexed: false` 表示已在磁盘发现文件，媒体服务器还没有返回对应轨道。App 显示「已保存，等待媒体库更新」。等媒体服务器更新后点「刷新字幕列表」，同一文件只显示一次。这个操作只核对所选文件，不触发全库扫描。旧版接口可能省略 `indexed` 和 `chinese`，客户端沿用原有列表和保存提示。

配置方法见[手动下载字幕](configuration.md#手动下载字幕)。
