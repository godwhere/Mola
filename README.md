<p align="center">
  <img src="Mola/Assets/Assets.xcassets/AppIcon.appiconset/app-icon.png" width="116" alt="雅思魔啦的猕猴桃图标">
</p>

# Mola · 雅思魔啦

Mola 是一款面向 IELTS Academic 的原生 iPhone 练习工具。我想让每天的练习可以从一个小任务开始：学一组词、读一段文章，或者做一项短练习。没做完的内容下次可以接着做，收藏和学习进度也留在本机。

本仓库是**源码和演示版**，不是 App Store 发布，也不附带完整题库、词典数据或音频包。Mola 是独立项目，与 IELTS 官方无关。

## 项目展示

下图为公开演示版在 iPhone 模拟器上的首次启动界面，不是 App Store 截图。

<img src="docs/images/mola-ios-start.png" width="245" alt="Mola 首次启动：基础学习、专项测试和收藏入口">

## 能体验什么

- **基础学习**：浏览词汇、语法和原创短文示例。阅读支持分段精读、点词、收藏和进度恢复。
- **每日**：从几分钟的短练习开始，在一个页面查看当天进度。
- **专项练习**：代码包含阅读、听力、写作和口语的练习流程。部分题目与音频依赖另行准备的资源，公开版不包含完整科目内容。
- **本机档案**：用 SwiftData 保存练习、草稿和收藏，支持记录和备份。体验本机功能不需要账号或 API Key。

## 本地运行

需要 macOS、Xcode 27.2 或兼容版本以及 iPhone 模拟器。应用部署目标为 iOS 17。

1. 打开 `Mola.xcodeproj`，选择 `Mola` scheme 和 iPhone 模拟器。
2. 按 `⌘R` 运行。试用时可以从「基础学习 → 文章」选择原创示例，或者进入「每日」。
3. 如要装到自己的 iPhone，请为 App 配置自己的 Bundle ID 和签名。无需使用作者的 Apple 或云服务账号。

在命令行构建模拟器版：

```sh
xcodebuild -project Mola.xcodeproj -scheme Mola \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## 代码结构

| 目录 | 用途 |
| --- | --- |
| `Mola/Features` | SwiftUI 页面、科目练习和交互 |
| `Mola/Domain`、`Mola/Application` | 题目、进度、计分、收藏和同步逻辑 |
| `Mola/Data`、`Mola/Platform` | SwiftData 持久化、备份、录音和下载 |
| `MolaTests`、`MolaUITests` | 客户端测试；包含需要完整资源或本地联调服务的用例 |
| `Server` | 可选的 Python/FastAPI 服务、PostgreSQL 迁移和服务端测试 |

服务端代码包含账号、学习档案同步、媒体、文字反馈和 StoreKit 联调。公开版不接作者的部署；启动服务前请看 [服务端说明](Server/README.md)。语音评估不在公开演示范围内。

## 许可和学习资料

原创源代码以 [MIT](LICENSE) 公开。项目标识、图片和学习资料不在该代码许可范围内。公开版不打包第三方词典、试题、范文、生成语音、远程音频索引或个人数据。详见 [第三方与内容边界](THIRD_PARTY_NOTICES.md)。

欢迎在 Issues 讨论界面、练习流程和离线使用。提交截图或日志前，请去掉姓名、学习记录、录音、账号和密钥。
