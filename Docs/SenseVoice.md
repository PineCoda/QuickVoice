# SenseVoice 按需增强包

普通用户可以先[构建基础版](Installation.md)。增强版适合需要第二套离线识别引擎的开发者。构建脚本不会下载依赖。下表是预览版所用的输入，第三方文件需自行从可信上游取得。

| 相对依赖目录的路径 | 来源线索 |
| --- | --- |
| `native/lib/libsherpa-onnx-c-api.dylib`、`native/lib/libonnxruntime.dylib` | sherpa-onnx 发布包 `sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2` 的 lib 目录 |
| `c-api.h` | 对应 sherpa-onnx 源码的 `sherpa-onnx/c-api/c-api.h` |
| `tokens.txt`、`model-LICENSE` | 与下方 SenseVoice 模型配套的词表和许可证，许可证原样保存为此文件名 |
| `silero_vad.int8.onnx` | [Silero v4 INT8 检测模型](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.int8.onnx)，仅 16 kHz |
| `model.int8.onnx` | 运行时主模型，构建时可省略。可选原生回归需要此文件 |

模型仓库为 `csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17`，固定修订和下载地址见 [SenseModel.swift](../src/SenseModel.swift)。文件身份以 [checksums](../src/Sense/checksums) 为准。若缺少精确版本，请使用基础版。不要为通过校验直接修改哈希。

项目的 [MIT 许可证](../LICENSE) 覆盖本项目代码和文档。第三方运行库、模型和词表各自保留原许可。构建时保留转换包原有的 `model-LICENSE` 指引，并将[第三方许可全文、来源和声明](../ThirdParty/README.md)校验后复制到增强版应用资源。基础版不携带增强组件。

## 构建

把依赖放在源码树之外。将示例目录改为实际绝对路径。

```sh
export QV_SENSE_DIR="$HOME/QuickVoiceDependencies"
sh src/Sense/check.sh &&
  sh src/build.sh --lite
```

`--lite` 为默认交付版本，构建时需要上述原生依赖，主模型可省略。指定 `--sense` 可构建内置两库的兼容版。指定 `--basic` 可构建不带增强入口的基础版。无参数构建时，设置 QV_SENSE_DIR 选择轻量版，未设置选择基础版。不会在构建时自动访问外网。

`src/Sense/check.sh` 按以下顺序校验文件。

1. 根据 [ThirdParty/SHA256SUMS](../ThirdParty/SHA256SUMS) 校验 7 份第三方材料，包括 1 份说明和 6 份上游原文。
2. 根据 [src/Sense/checksums](../src/Sense/checksums) 校验 `QV_SENSE_DIR` 中的 6 个构建输入。主模型 `model.int8.onnx` 不参与构建校验。

`sh src/build.sh --sense` 在创建 `build/sense.*` 前也会执行上述检查。打包时，脚本把 7 份材料和清单本身共 8 个文件复制到应用的 `Contents/Resources/ThirdParty/`，再次校验这 7 份材料，并确认依赖目录中的 `model-LICENSE` 与随包的 `SenseVoice-upstream-LICENSE.txt` 逐字节一致。

构建成功后，最后一行显示应用的完整路径。按[安装说明](Installation.md)将该应用移到应用程序目录。轻量版带助手、语音活动检测模型、词表和许可。两份动态库和主模型在需要时安装，主程序不加载它们。

## 启用和验证

在「设置 → 常用」选择 Hugging Face 或 ModelScope。首次点击会先下载 GitHub 上的 sherpa-onnx v2.0.4 运行库（发布版使用同团队签名的 9,169,064 字节压缩包，自编译默认使用上游 9,360,453 字节压缩包），再下载所选模型（239,233,841 字节）。只有两份校验过的库会被安装，来源见[第三方材料](../ThirdParty/README.md)。已有匹配文件自动复用。也可导入已有匹配的 `model.int8.onnx`。导入带模型的应用副本时只取模型文件。应用验证大小和 SHA-256。下载模型和上传录音是两种独立操作。

选「仅本机」，在「高级 → 本机识别用」选择自动、苹果或增强包。自动模式优先使用就绪的增强包，否则使用苹果听写。固定选择增强包但资源不可用时需要补齐资源或改回自动。

### 驻留实验

常规构建在一句完成后退出助手。只有增强版可在编译时设置 `QV_SENSE_REUSE=1`。该实验不会改变轻量版的离线运行库，也不需要把个人配置拷进测试目录。详见[性能对照](Performance.md)。

### 制作离线包并测试

官方轻量版需要匹配的签名运行库。离线准备时将 [QuickVoice-runtime-2.0.4-arm64.tar.bz2](https://github.com/PineCoda/QuickVoice/releases/download/v2.5.21-rc.2/QuickVoice-runtime-2.0.4-arm64.tar.bz2) 和模型放在 QV_SENSE_DIR 中，执行 `QV_SIGNED_RUNTIME=1 sh src/Sense/pack.sh`。旧的自编译包如使用上游临时签名库，需重新打包，可复用原模型。

自编译默认版将原始 `sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2` 和 `model.int8.onnx` 放在 QV_SENSE_DIR 下。以下脚本生成一个包含这两个文件的文件夹。在轻量版选择「从文件导入…」并选中整个 .qvsense 文件夹。单独导入模型不下载运行库。再分发前须核实压缩包内所有组件的许可。

```sh
APP="$(sh src/build.sh --lite)" &&
  PACK="$(sh src/Sense/pack.sh)" &&
  QV_TEST_APP="$APP" QV_TEST_PACK="$PACK" python3 -B tests/pack.py --native
```

该测试使用独立临时目录和本机合成语音，网络响应由本地文件模拟。不会打开麦克风。

### 内置运行库版回归

可选测试需要本机已安装简体中文听写资源、Tingting 合成语音和完整依赖含主模型。沿用上面设置的环境变量，在源码根目录运行以下命令。

```sh
MANIFEST="$PWD/src/Sense/checksums"
(cd "$QV_SENSE_DIR" && shasum -a 256 -c "$MANIFEST") &&
  APP="$(sh src/build.sh --sense)" &&
  QV_TEST_APP="$APP" python3 -B tests/routes.py --native
```

测试通过 `say` 和 `afconvert` 在临时目录生成固定普通话短句，经过键盘 PCM 和模拟遥控器 ADPCM 两条输入路径。检查两种本机引擎、静音、长停顿后的尾句及取消。测试不需要麦克风和真实云端。如系统语音服务不可用，请先核对语言资源和桌面会话。

### ModelScope 备用源

可手动选择 [ModelScope 镜像](https://modelscope.cn/models/WEAAEW/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17)。固定文件修订为 860e3f03644fb4d979bfd93c4ef345c93c0feaf8，允许 HTTPS 跳转到 cdn-lfs-cn-1.modelscope.cn。不会自动访问另一下载站。两个来源均要求 239,233,841 字节及 SHA-256 `c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51`。失败时保留已安装的文件。
