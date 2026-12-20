<div align="center">

# codex-desktop-model-picker-patch

**让 Codex 桌面版（Windows）的模型选择器显示自定义模型**

一个给 AI 智能体用的 Skill：自动完成诊断、打补丁、重新打包、签名、安装和验证。

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows11&logoColor=white)
![Verified versions](https://img.shields.io/badge/Codex%20Desktop-26.727%20%7C%2026.1215-10A37F)
![Dependencies](https://img.shields.io/badge/Dependencies-Python%20stdlib%20only-3776AB?logo=python&logoColor=white)

[脚本](#脚本) · [目录结构](#目录结构) · [原理](#原理) · [cc-switch](#cc-switch) · [修改供应商名称](#修改左下角的供应商名称) · [安装](#安装) · [使用](#使用) · [注意事项](#注意事项) · [English](#english)

</div>

Codex 桌面版在未登录 OpenAI 账号、使用自定义供应商和 `model_catalog_json` 时，模型选择器不显示自定义模型：只显示 GPT，或者列表为空。后端已经正确返回了这些模型，问题出在界面代码在显示前做的一次过滤（[openai/codex#19694](https://github.com/openai/codex/issues/19694)）。修改 `config.toml` 无效，只能修改应用包里的界面代码。本 Skill 把修改、打包、签名、安装和验证的完整流程写成智能体可以自动执行的操作。

## 脚本

| 脚本 | 作用 |
|---|---|
| `patch_webview.py` | 打补丁并更新校验值（26.1215 及之后） |
| `verify_asar.py` | 全量核对 asar |
| `uia_dump.ps1`、`uia_menu.ps1` | 检查模型按钮和菜单 |
| `asar_probe.py`、`model_list.py` | 分析新版本时使用 |
| `picker_patch.py` | 旧版本（26.727）的补丁脚本 |
| `repack.ps1` | 打包并签名 |
| `trust_cert.ps1` | 把签名证书加入“受信任的人” |
| `install.ps1` | 作为升级安装 |
| `close_app.ps1` | 关闭应用 |

## 目录结构

```
codex-desktop-model-picker-patch/
├── SKILL.md                      # 智能体读取的流程说明：诊断、打补丁、打包、安装、验证的步骤和命令
├── references/
│   └── how-the-filter-works.md   # 过滤原理、完整性校验、新版本的分析方法
└── scripts/                      # 上表中的脚本
```

## 原理

界面代码先向后端请求模型列表（`model/list`），显示之前再过滤一遍。未登录 OpenAI 账号时，不在允许范围内的模型被丢弃。补丁修改的就是这段过滤代码。应用版本不同，代码的位置和写法也不同。

### 旧版本：26.727.4816.0

- **文件**：`webview/assets/app-initial-<哈希>.js`，打包在 `app\resources\app.asar` 里。
- **查找方式**：文件名里的哈希每个版本都会变，脚本不按文件名或位置查找，而是按代码形状找到过滤条件。
- **过滤条件**：

  ```js
  e?.has(r.model)===!0||(i&&t!==`amazonBedrock`?n.has(r.model):!r.hidden)
  ```

  远程开关 `i`（`use_hidden_models`）打开时，只有出现在远程白名单 `n` 里的模型才显示。白名单里只有 GPT 的模型名，自定义模型全部被丢弃。
- **改法**：把 `!==` 改成 `===`，共 2 处，每处 1 个字节。

  ```js
  i&&t!==`amazonBedrock`   →   i&&t===`amazonBedrock`
  ```

  改完后白名单只对 Bedrock 登录生效，其余情况显示所有未隐藏的模型。

### 当前版本：26.1215.5372.2

- **文件**：界面代码移到了 `app\resources\webview.asar`（约 447 MB，15337 个文件）。`app.asar` 里只剩主进程代码，没有过滤逻辑。文件名同样带哈希，脚本同样按代码形状查找。
- **过滤条件**：远程开关和白名单已经不存在，改为两处“模型被标成 hidden 就不显示”的判断，分别在两个文件里。
- **改法**：把两处对 hidden 的判断改成恒为真。替换前后的文本长度相同。

| 文件 | 过滤条件 | 改法 |
|---|---|---|
| `webview/assets/async/749749.f56c6e8c76.js` | `e?.has(r.model)===!0\|\|"codex-auto-review"!==r.model&&!r.hidden` | `!r.hidden` 改为 `!0`，后补空格 |
| `webview/assets/async/440541.e375b050fa.js` | `nQ=({hidden:e,model:t})=>!e\|\|…` | `!e\|\|` 改为 `!0\|\|` |

### 除了代码，还要改三处

1. **完整性校验值**（26.1215 起）。应用有两层校验，任何一层对不上，进程都会被直接结束：
   - `webview.asar` 的头部记录着每个文件的 SHA256；
   - `ChatGPT.exe` 的资源表里固定了 asar 头部本身的 SHA256。

   修改文件内容后，要更新头部里这两个文件的哈希，以及 `ChatGPT.exe` 里 `webview.asar` 的头部哈希。只改代码而不更新校验值，应用会在启动后立刻退出。`patch_webview.py` 一次完成代码和校验值的修改。
2. **版本号**。应用清单里的版本号末位加 1，新包才能作为升级安装，应用数据和配置得以保留。
3. **签名**。用一张自签名证书给新包签名，并把证书公钥加入本机的“受信任的人”存储。

后两处由 `repack.ps1` 和 `trust_cert.ps1` 完成。完整的代码分析见 [references/how-the-filter-works.md](references/how-the-filter-works.md)。

## cc-switch

[cc-switch](https://github.com/farion1231/cc-switch) 用来管理供应商配置。它通过改写 `~/.codex/config.toml` 切换供应商和模型，并生成模型目录文件 `~/.codex/cc-switch-model-catalog.json`，`config.toml` 里的 `model_catalog_json` 指向这个文件。

本 Skill 修改的是应用包里的界面代码，不依赖 cc-switch，是否使用它都可以。使用 cc-switch 时需要注意以下几点：

- **手工修改的配置会被覆盖。** cc-switch 切换供应商时会按自己的模板重写整个 `config.toml`。要让设置保留，应修改 cc-switch 里的供应商配置。
- **更新模型后要重启应用。** 模型目录文件只在 Codex 启动时读取。
- **选择器里的模型数量取决于目录文件。** 使用本地目录文件时，界面目录会整体替换内置的模型列表。
- **请求返回 401 `Consumer authentication failed` 时，问题在密钥，与补丁无关。** 供应商读取的密钥不是网关认的那一个。用 cc-switch 为这个供应商保存的每个密钥分别请求 `<base_url>/models`，找出被接受的那个，再把供应商配置里的 `env_key = "…"` 换成 `experimental_bearer_token = "<被接受的密钥>"`。`config.toml` 和 cc-switch 的模板都要改，然后重启应用。
- **修改远程的模型配置后，必须重启客户端 Codex 在远程服务器上对应的进程，只重启客户端没有用。** 模型列表来自远程机器上的 `~/.codex`。客户端在远程服务器上维持一个常驻的后端进程（`codex app-server --listen unix://`），模型目录只在它启动时读取一次。关闭再打开客户端，这个进程仍在运行，远程项目下看到的还是旧的模型列表。让它重新读取配置有两种办法：
  - 在客户端里对该主机执行“重启连接”。它重启的是服务器上的进程，不是客户端，并且会中断那台主机上正在运行的任务。
  - 关闭客户端，在远程服务器上结束 `codex app-server --listen unix://` 这个进程（先确认它下面没有正在运行的任务），再打开客户端，它会自动重连并启动新的进程。

  网页端（例如 codex-webui）在服务器上使用的是另一个进程（`codex app-server --stdio`），同样要单独重启。排查步骤见 [references/how-the-filter-works.md](references/how-the-filter-works.md) 的“远程主机上的后端进程”。

打补丁之前先确认后端能列出模型。列不出来说明是配置问题，打补丁解决不了：

```powershell
& "<应用安装目录>\app\resources\codex.exe" debug models
python scripts/model_list.py "<应用安装目录>\app\resources\codex.exe"    # 列出每个模型和它的 hidden 标记
```

## 修改左下角的供应商名称

应用左下角显示的是 `~/.codex/config.toml` 里当前供应商的 `name`。当前供应商是 `config.toml` 顶部的 `model_provider` 所指向的那一个：

```toml
model_provider = "dashscope"

[model_providers.dashscope]
name = "火山 AI 网关"      # 左下角显示的就是这一行
```

修改名称：

1. 打开 `~/.codex/config.toml`，把 `[model_providers.<当前供应商>]` 下的 `name` 改成新名称。
2. 如果使用 cc-switch，还要修改它为这个供应商保存的配置模板里的 `name`，否则下次切换供应商时会被改回去。只改 cc-switch 里显示的供应商名称不够，那个名称不会写入 `config.toml`。cc-switch 把模板保存在 `~/.cc-switch/cc-switch.db` 的 `providers` 表中，每条记录的 `settings_config` 字段里。
3. 重启 Codex 应用。

## 环境要求

| 项目 | 要求 |
|---|---|
| 操作系统 | Windows 10 / 11（在 Windows 26H2、内部版本 26300 上验证） |
| 应用 | Microsoft Store 安装的 Codex 桌面版，包名 `OpenAI.Codex`（旧版本为 `OpenAI.CodexBeta`） |
| 智能体 | 支持 `.agents/skills` 约定的智能体，例如 ZCode |
| 运行脚本 | Python 3（仅用标准库）、Windows PowerShell 5.1 |
| 打包工具 | Windows SDK 中的 `makeappx.exe` 和 `signtool.exe` |
| 权限 | 信任新的签名证书时需要管理员确认 |

已验证的应用版本是 `26.727.4816.0` 和 `26.1215.5372.2`。其他版本能否使用，取决于过滤代码的形状是否变化。

## 安装

```bash
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git ~/.agents/skills/codex-desktop-model-picker-patch
```

Windows PowerShell：

```powershell
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git "$env:USERPROFILE\.agents\skills\codex-desktop-model-picker-patch"
```

不需要安装其他依赖。

## 使用

对智能体说：

> Codex 桌面版的模型选择器里看不到我配置的模型，帮我修一下

> Codex 更新了，重新打包一下应用

智能体会先诊断，再列出将要做的改动并征得同意，然后执行。全过程约 3 到 5 分钟，其中打包占大部分时间。

它会改动系统，主要是三件事：把一张自签名证书加入本机的“受信任的人”存储；用自签名版本覆盖安装应用；修改 `ChatGPT.exe` 里的一个校验值。`~/.codex` 下的配置和会话不受影响。完整步骤见 [SKILL.md](SKILL.md)。

## 注意事项

- **应用更新会覆盖补丁。** Microsoft Store 安装新版本后，需要重新执行一次。
- **补丁版本显示为开发者签名。** 安装后在系统中显示为 `Developer`，这是自签名证书造成的。
- **回到官方版本**：在 Microsoft Store 里更新或修复应用。

## English

**codex-desktop-model-picker-patch** is an agent skill for Windows that makes the Codex desktop app's model picker show models from custom providers and `model_catalog_json`. The picker hides them because the UI filters the model list before rendering it ([openai/codex#19694](https://github.com/openai/codex/issues/19694)).

The skill patches the UI bundle, keeps the bundle's SHA256 integrity metadata consistent, repacks the MSIX, signs it with a local certificate, installs it as an upgrade, and verifies the result. It also covers re-applying the patch after an app update. Requires Python 3 (standard library only), Windows PowerShell 5.1 and the Windows SDK tools `makeappx.exe` and `signtool.exe`.

```bash
git clone https://github.com/qin-xun/codex-desktop-model-picker-patch.git ~/.agents/skills/codex-desktop-model-picker-patch
```

The documentation is written in Chinese.

## 免责声明

- 本项目是独立的个人项目，与 OpenAI 没有关联。Codex 和 ChatGPT 是 OpenAI 的商标。
- 本项目会修改应用包的内容，这可能不符合应用的使用条款，请自行评估风险。
- 本项目按“原样”提供，不对因使用它造成的损失负责。

## 许可证

[MIT](LICENSE)
