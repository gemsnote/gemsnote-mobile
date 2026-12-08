# Gemsnote Mobile

珠玑笔记移动客户端，使用 Flutter 从零开发，同时支持 Android 和 iOS。界面与交互沿用新的 Gemsnote Web 端设计（同一套设计令牌与信息架构），不是从 Leanote Android 客户端改造而来。

客户端只使用 Gemsnote API2，当前版本为 2.0.0，要求服务端 API2 至少为 2.0.0；首次登录从服务端建立本地 SQLite 离线缓存。

主要功能：

- API2 登录、服务端与最低客户端版本校验
- 笔记本、笔记正文和标签的首次全量下载
- 按“服务端地址 + 用户 ID”隔离的 SQLite 离线缓存
- token 安全存储和离线恢复登录状态
- 完整离线笔记、笔记本、标签、搜索、历史、资源和冲突处理
- 长按笔记进入多选，点击增减选择，通过顶部菜单批量移动、共享或删除
- 搜索可选择当前或所有笔记本；回收站笔记原笔记本已删除时，恢复需选择新的目标笔记本
- Markdown 与富文本编辑、图片和附件、系统分享及 Android 后台同步
- 共享内容统一只读，支持“我共享的”、个人笔记本归属和独立副本；复制正文、图片和附件后可自行编辑
- 账号支持头像、用户名、密码与邮箱验证，邮件发送进度及中英文提示
- AI 助手与 MCP 工具（模型与工具调用需要联网，见 [AI 助手](docs/AI.md)）

开发环境与验证命令见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

Android 签名构建与版本 tag 自动发布见 [docs/RELEASE.md](docs/RELEASE.md)。普通分支 push/PR 只运行检查与测试；iOS 正式发布仍待实现。

界面、网络与存储均为独立的 Flutter 实现，没有复用 Leanote Android 客户端的代码；旧 Android 归档仅供对照，见删除前的 Git 提交 `bdd25d6`。
项目采用 GNU GPL v2（见 [LICENSE](LICENSE)），与 [Gemsnote 主仓库](https://github.com/gemsnote/gemsnote) 及其上游 Leanote 项目保持一致；修改和分发时请同时遵守这些项目的许可证要求。
