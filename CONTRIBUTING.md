# 参与 QuickVoice 开发

先看[二次开发指南](Docs/Development.md)和[隐私说明](SECURITY.md)。只修改一类行为，先补能复现旧问题的测试。界面用语或数据流变化时同步更新中英文说明。

## 本地验证

```sh
sh tests/verify.sh
sh src/build.sh --basic
```

测试需要 Python 3、Xcode 和 Swift 工具链。可选识别引擎按[依赖说明](Docs/SenseVoice.md)另测。原始 SHA256SUMS 只校验未编辑的发布快照，维护者打包时刷新。不要把真实配置、录音、模型、个人路径或签名材料提交到仓库。

## 提交前

- 写清复现步骤、修复前后结果、测试环境和未测项。首句成功以目标输入框实际出现一次正确文字为准。
- 输入相关改动同时覆盖延迟就绪、用户切换目标、受保护字段和取消。测试用虚构文字，避免操作私人应用。
- 提交自己有权分发的改动。第三方材料请附来源、版本和许可。未经审阅不添加下载或上传行为。
- 安全问题请走 [SECURITY.md](SECURITY.md) 的私密渠道，不在公开讨论区披露。

## English

Start with a minimal failing test. Run the commands above and report the environment, observed results and any gaps. Use synthetic data only. Keep credentials, recordings and build outputs out of patches. Document new dependencies and their licenses. Report security concerns privately using the repository’s Security tab once enabled. If unavailable, wait for a private contact channel.
