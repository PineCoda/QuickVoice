# QuickVoice Community · 增强版第三方材料

基础版使用系统框架。下列第三方文件用于可选的增强构建，源码包只附许可、声明和核对依据。增强应用在签名前将本目录的清单与所列文件放入 `Contents/Resources/ThirdParty/`。项目 MIT 许可不替代各组件的条款。

| 组件与版本 | 本项目使用的文件 | 随附原文 |
| --- | --- | --- |
| sherpa-onnx v2.0.4 · k2-fsa | C API 头文件和动态库 | [Apache-2.0](sherpa-onnx-LICENSE.txt) |
| ONNX Runtime 1.28.2 · Microsoft | 推理动态库 | [MIT](onnxruntime-LICENSE.txt) · [上游第三方声明](onnxruntime-ThirdPartyNotices.txt) |
| Silero VAD v4 · Silero Team | k2-fsa 导出的 16 kHz INT8 检测模型 | [MIT](silero-vad-LICENSE.txt) |
| SenseVoiceSmall · Alibaba Group / FunAudioLLM | 2024-07-17 ONNX 转换包的 INT8 模型与配套词表 | [转换包原始指引](SenseVoice-upstream-LICENSE.txt) · [FunASR 模型开源协议 1.1](SenseVoice-MODEL_LICENSE.txt) |

## 来源与版本核对

1. **sherpa-onnx**　使用 [v2.0.4 的 arm64 共享库包](https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2)。压缩包 SHA-256 为 `2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5`。两份动态库均取自此包的 lib 目录，未修改源码，构建时对副本重新临时签名。[C API 头文件](https://github.com/k2-fsa/sherpa-onnx/blob/4d40f91e0ddedf4bc7937aee5a2ca5862785a745/sherpa-onnx/c-api/c-api.h) 和 [许可证](https://github.com/k2-fsa/sherpa-onnx/blob/4d40f91e0ddedf4bc7937aee5a2ca5862785a745/LICENSE) 对应同一发布修订。
2. **ONNX Runtime**　版本由库内版本和 [sherpa-onnx 的 macOS arm64 构建定义](https://github.com/k2-fsa/sherpa-onnx/blob/4d40f91e0ddedf4bc7937aee5a2ca5862785a745/cmake/onnxruntime-osx-arm64.cmake) 交叉确认。附 [v1.28.2 许可](https://github.com/microsoft/onnxruntime/blob/33ca9628233dc8f002435e868d4c2e9f82766ca1/LICENSE) 及同版 [ThirdPartyNotices.txt](https://github.com/microsoft/onnxruntime/blob/33ca9628233dc8f002435e868d4c2e9f82766ca1/ThirdPartyNotices.txt) 全文。该声明覆盖上游列出的依赖，保留原作者署名和公开联系方式，不能据此推定当前构建包含所有列举的组件。
3. **Silero VAD**　使用 [k2-fsa 发布的 silero_vad.int8.onnx](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.int8.onnx)。文件内元数据注明 Silero v4、k2-fsa 导出和仅保留 16 kHz 分支。下载地址可变，以源码中的哈希为准。附 [Silero v4.0 许可](https://github.com/snakers4/silero-vad/blob/v4.0/LICENSE)。
4. **SenseVoiceSmall**　[转换版固定修订](https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tree/2365baeacb507f821a0c8120fcee3d484dba7a07) 提供模型、词表和一行许可指引。另按 [原模型卡](https://huggingface.co/FunAudioLLM/SenseVoiceSmall/blob/b89267fa807589e4cdafce084da4ed022326d062/README.md) 附 [FunASR 模型协议原文](https://github.com/modelscope/FunASR/blob/58830eca4012644aac0c3218c3ccc7d98f003fda/MODEL_LICENSE)，请保留模型名和来源署名。转换包未为词表单列独立许可，分发前需核实转换产物和词表的授权范围。主模型由用户另行下载或导入，不随源码或应用打包。

## 复验与更新

在本目录运行 `shasum -a 256 -c SHA256SUMS`，核对本说明和全部附文。构建输入另由源码的 `src/Sense/checksums` 固定，校验在重签名前执行。更新依赖时重新核对上游修订、实际文件、许可和声明，再更新两处清单。公开分发二进制前，还需复核实际链接和随应用分发的全部组件。
