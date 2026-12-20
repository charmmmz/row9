# 字幕管理与下载

iPhone 和 iPad 从影片详情的「版本与文件」进入。服务端与 Web 共用[字幕处理逻辑](../web/backend/subtitles.py)，负责核对视频、查询 Assrt、检查压缩包和写入文件。客户端只选择文件，不接收供应商凭据，也不指定服务器路径。

[SubtitleStore](../ios/Row9/Row9App/Features/Subtitles/SubtitleStore.swift) 管理目标文件、筛选、候选、确认和保存状态。[SubtitleManager](../ios/Row9/Row9App/Features/Subtitles/SubtitleManager.swift) 负责 iPhone 和 iPad 的界面。后续 tvOS 可复用前者，单独实现遥控器焦点与返回操作。

## 选定文件

下列路径都相对于 `/api/v1/mobile/companion/`，通过个人账号登录。读取 `GET capabilities`，仅在 `subtitleManagement` 为真且能核对文件时显示入口。旧服务端继续展示原有轨道资料。

通过 `GET films/{kind}/{mid}/library` 读取馆藏。剧集用查询参数 `season` 指定季号，`mid` 为 `local` 时必须用 `item` 指定片库条目。选定电影的 `versions` 或指定季的 `episodes[集号]` 中的一份文件后，四步字幕请求都使用同一组字段。

| 字段 | 取值 |
| --- | --- |
| `kind`、`mid` | `MOV` 或 `TV`，以及 TMDB 数字编号字符串。未识别时用 `local`。 |
| `item`、`key` | 所选版本自己的 `item_id` 和 `file_key`。同一影片在多个片库有副本时，影片级编号可能为空。 |
| `season`、`episode` | 电影均为整数 0，剧集使用当前季号和集号。 |

更换文件或分集后重新开始。列表下标会随媒体服务器的排序改变，不能用来恢复下载确认。

## 操作顺序

四步均通过 `POST library/subtitles/{操作}` 发送 JSON。只在用户主动搜索后访问 Assrt。使用 `GET library/subtitle-preferences` 读取当前账号的语言与同名处理偏好。

| 操作 | 附加字段 | 界面行为 |
| --- | --- | --- |
| `list` | 无 | 展示 `tracks`。若 `known` 为假，空列表表示未能核实。若 `reason` 非空，显示原因并关闭搜索。 |
| `search` | 无 | 展示 `results` 并按语言、格式筛选。片源匹配只表示发布名中的规格相符。 |
| `preview` | 所选结果的 `candidate` | 查看 `options` 中适用的字幕文件和预定保存名。这一步不写入视频目录。 |
| `save` | 所选选项的 `ticket`、`mode`、`confirmed` | 另存用 `copy` 和 `false`。仅在 `can_replace` 为真且用户再次确认同一文件后，使用 `replace` 和 `true`。跳过时不发送请求。 |

搜索和另存需要「我的媒体库」和「下载管理」，替换还需要「媒体整理」。候选和保存凭证各自有效 5 分钟，绑定登录会话及视频文件。若已过期或文件变化，重新查找并核对。保存后重新读取列表，只更新目标文件。遇到超时先核对列表，不自动重试写入。

配置方法见[手动下载字幕](configuration.md#手动下载字幕)。
