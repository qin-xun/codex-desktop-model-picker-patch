<div align="center">

# codex-desktop-model-picker-patch

**让 Codex 桌面版（Windows）的模型选择器显示你自己配置的模型**

一个给 AI 智能体用的 Skill：一句话完成诊断、打补丁、重新打包、签名、安装和验证。

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows11&logoColor=white)
![Verified versions](https://img.shields.io/badge/Codex%20Desktop-26.727%20%7C%2026.1215-10A37F)
![Dependencies](https://img.shields.io/badge/Dependencies-Python%20stdlib%20only-3776AB?logo=python&logoColor=white)

[问题背景](#问题背景) · [功能](#功能) · [环境要求](#环境要求) · [安装](#安装) · [使用方法](#使用方法) · [工作原理](#工作原理) · [注意事项](#注意事项) · [English](#english)

</div>

## 问题背景

Codex 桌面版（Microsoft Store 安装的 Windows 版）在未登录 OpenAI 账号、通过自定义供应商和 `model_catalog_json` 使用自己的模型时，模型选择器里看不到这些模型：要么只显示 GPT，要么列表是空的。

后端其实已经正确返回了这些模型，`codex debug models` 和 CLI 里的 `/model` 都能看到它们。问题出在界面代码：显示之前会先过滤一遍，把不在允许范围内的模型丢弃（[openai/codex#19694](https://github.com/openai/codex/issues/19694)）。修改 `config.toml`、更换供应商管理工具都不起作用，只能修改应用包里的界面代码。

手动修复要经过复制安装目录、修改 asar、重新打包、生成证书、签名、加入信任、安装、验证等步骤，耗时且容易出错：少改一处校验值，应用就会一启动就退出。这个 Skill 把整套流程写成智能体可以自动执行的操作，并在动手前说明它会对系统做哪些改动。

## 功能

- **诊断**：三步确认问题是否出在界面过滤上，包括后端能否列出模型、已安装的是官方版还是补丁版、补丁是否完整。
- **打补丁**：按代码形状定位过滤条件，不依赖文件名和字节偏移；兼容新旧两种版本的文件布局。
- **同步完整性校验**：26.1215 起 asar 带有两层 SHA256 校验，补丁会一并更新，避免打完补丁后应用闪退。
- **重新打包、签名、安装**：版本号自动加一，作为升级安装，应用数据和配置保留。
- **验证**：核对已安装文件，检查进程是否稳定、有没有新的崩溃转储，并通过 Windows 界面自动化读取模型菜单的内容。
- **收尾**：删除签名证书的私钥，说明如何清理旧证书和回到官方版本。
- **注意事项**：应用更新后如何重打、cc-switch 对配置的影响、供应商名称的来源等。

## 环境要求

| 项目 | 要求 |
|---|---|
| 操作系统 | Windows 10 / 11（在 Windows 26H2、内部版本 26300 上验证） |
| 应用 | Microsoft Store 安装的 Codex 桌面版，包名 `OpenAI.Codex`（旧版本为 `OpenAI.CodexBeta`） |
| 智能体 | 支持 `.agents/skills` 约定的智能体，例如 ZCode |
| 运行脚本 | Python 3（仅用标准库）、Windows PowerShell 5.1 |
| 打包工具 | Windows SDK 中的 `makeappx.exe` 和 `signtool.exe` |
| 权限 | 信任新的签名证书时需要管理员确认，其余步骤不需要 |

已验证的应用版本：`26.727.4816.0`、`26.1215.5372.2`。其他版本能否使用，取决于过滤代码的形状是否变化；Skill 里写了对新版本进行分析的方法。

## 安装

把仓库克隆到用户级的技能目录：

```bash
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git ~/.agents/skills/codex-desktop-model-picker-patch
```

Windows PowerShell：

```powershell
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git "$env:USERPROFILE\.agents\skills\codex-desktop-model-picker-patch"
```

不需要安装任何依赖。

## 使用方法

安装后，在智能体里直接描述问题，例如：

> Codex 桌面版的模型选择器里看不到我配置的模型，帮我修一下

> Codex 更新了，重新打包一下应用

> Codex 打完补丁后一启动就退出

智能体会加载这个 Skill，先做诊断，再说明将要进行的改动并征得同意，然后执行完整的流程。整个过程约 3 到 5 分钟，其中打包占大部分时间。

流程会改动系统，开始前请留意智能体列出的这几项：

1. 把一张自签名证书加入本机的“受信任的人”存储。
2. 用自签名版本覆盖安装当前应用。
3. 修改 `ChatGPT.exe` 里的一个校验值，它原有的 OpenAI 签名随之失效。
4. 关闭并重新启动应用。

`~/.codex` 下的配置和会话记录不受影响。

也可以不通过智能体，直接运行 `scripts/` 目录里的脚本。完整的步骤和每条命令的预期输出见 [SKILL.md](SKILL.md)。

<details>
<summary>仓库结构</summary>

```
codex-desktop-model-picker-patch/
├── SKILL.md                            # 智能体读取的流程说明
├── references/
│   └── how-the-filter-works.md         # 过滤原理、完整性校验、新版本分析方法
└── scripts/
    ├── patch_webview.py                # 26.1215 及之后：打补丁并更新两层校验值
    ├── verify_asar.py                  # 对整个 asar 做全量核对
    ├── picker_patch.py                 # 旧版本：修改 app.asar 里的过滤条件
    ├── repack.ps1                      # 清理、版本号加一、打包、签名
    ├── trust_cert.ps1                  # 把证书公钥加入“受信任的人”
    ├── install.ps1                     # 作为升级安装
    ├── close_app.ps1                   # 关闭应用
    ├── uia_dump.ps1                    # 只读查看界面元素
    ├── uia_menu.ps1                    # 展开模型菜单并读取内容
    ├── asar_probe.py                   # 查看 asar 头部，分析新版本时使用
    └── model_list.py                   # 查询后端返回的模型及其 hidden 标记
```

</details>

## 工作原理

界面目录从后端请求 `model/list`，再经过两处判断，模型被标记为隐藏就不显示。补丁把这两处判断改成恒为真，替换前后的文本长度相同，文件布局不变。

从 26.1215 起，应用还会校验 asar 文件的内容：asar 头部记录着每个文件的 SHA256，可执行文件里又固定了 asar 头部本身的 SHA256。所以补丁在修改代码的同时，会更新头部里对应文件的哈希，以及可执行文件里固定的头部哈希。

详细的代码分析见 [references/how-the-filter-works.md](references/how-the-filter-works.md)。

## 注意事项

- **应用更新会覆盖补丁。** Microsoft Store 安装新版本后，选择器会再次变空，需要重新执行一次流程。
- **补丁版本显示为开发者签名。** 安装后在系统中显示为 `Developer`，这是自签名证书造成的，属于预期现象。
- **回到官方版本**：在 Microsoft Store 里更新或修复应用即可，之后可以删除不再使用的补丁证书。
- **不要直接修改 `WindowsApps` 目录里的文件。** 系统会拒绝写入，可行的方法始终是复制出来修改，再重新打包安装。

## English

**codex-desktop-model-picker-patch** is an agent skill for Windows that makes the Codex desktop app's model picker show the models you configured yourself (custom providers and `model_catalog_json`). The picker hides them because the UI filters the list before rendering it ([openai/codex#19694](https://github.com/openai/codex/issues/19694)); configuration changes do not help.

The skill diagnoses the problem, patches the UI bundle (and keeps the bundle's SHA256 integrity metadata consistent), repacks the MSIX, signs it with a local certificate, installs it as an upgrade, and verifies the result. It also covers re-applying the patch after an app update. Requires Windows, Python 3 (standard library only), Windows PowerShell 5.1 and the Windows SDK tools `makeappx.exe` and `signtool.exe`; admin consent is needed once to trust the signing certificate.

Install it into your agent's user-level skills folder:

```bash
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git ~/.agents/skills/codex-desktop-model-picker-patch
```

Then tell your agent, for example: "The Codex desktop app's model picker doesn't show my custom models. Fix it." The documentation is written in Chinese.

## 免责声明

- 本项目是独立的个人项目，与 OpenAI 没有关联，也未获得其认可。Codex 和 ChatGPT 是 OpenAI 的商标。
- 本项目会修改应用包的内容。使用前请了解这可能不符合应用的使用条款，并自行评估风险。
- 本项目按“原样”提供，不对因使用它造成的任何损失负责。

## 许可证

[MIT](LICENSE)
