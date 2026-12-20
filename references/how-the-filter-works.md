# 过滤原理与新版本分析

## 现象

Codex 桌面版（Windows）的模型选择器不显示 `model_catalog_json` 里配置的自定义模型：只显示 GPT，或者在删掉 GPT 条目后整个列表为空。而后端完全正常，`codex debug models` 能列出全部模型，桌面端日志里 `model/list` 请求也全部成功。CLI 的 `/model` 不受影响。

另一种现象是打完补丁后应用一启动就退出，这和过滤无关，是完整性校验造成的，见“完整性校验（26.1215 起）”。

## 根因（以 26.727.4816.0 的代码为准）

界面代码在 `app.asar` 内的 `webview/assets/app-initial-<哈希>.js`。文件名里的哈希每个版本都会变，不要按文件名或偏移量定位，`picker_patch.py` 按代码形状定位。

界面从远程配置（Statsig 动态配置 `107580212`）读取三个值，默认值是“不过滤”：

```js
function V$r(e){let t=tl(X()).safeParse(e.available_models),n=Qc().safeParse(e.use_hidden_models),r=X().safeParse(e.default_model);
  return{availableModels:new Set(t.success?t.data:U$r),useHiddenModels:n.success?n.data:W$r.useHiddenModels,defaultModel:r.success?r.data:W$r.defaultModel}}
// 默认：U$r=[], W$r={availableModels:new Set([]),useHiddenModels:!1,defaultModel:`gpt-5.5`}
```

每个模型要经过下面的判断才会显示：

```js
function J$r({additionalAvailableModels:e,authMethod:t,availableModels:n,model:r,useHiddenModels:i}){
  return e?.has(r.model)===!0||(i&&t!==`amazonBedrock`?n.has(r.model):!r.hidden)}
```

- 远程开关 `use_hidden_models` 为 false 时，显示所有未隐藏的模型，这是正常情况。
- 开关为 true 时（issue 中的报告指出未登录 OpenAI 账号的会话会走到这里），只有出现在远程白名单 `available_models` 里的模型才显示。白名单里是 GPT 的模型名，自定义模型全部被丢弃。
- 第一个参数 `additionalAvailableModels` 可以直接放行模型，但模型选择器调用时传的是空值，所以这个入口在 26.727.4816 里不起作用：

```js
let{data:v,status:y}=Jj({additionalAvailableModels:void 0,hostId:l.hostId})
```

同样的过滤在“自动化”功能的模型列表里还有一处：

```js
n.filter(e=>i.useHiddenModels&&r!==`amazonBedrock`?i.availableModels.has(e.model):!e.hidden)
```

补丁把这两处的 `!==` 改成 `===`（各 1 个字节，文件长度不变）。这样白名单分支只对 Bedrock 登录生效，其余情况都回到“显示所有未隐藏的模型”。后端会根据目录文件里的 `visibility` 标记隐藏状态，所以仍然可以通过把某个模型设为 `hidden` 来隐藏它。

这也解释了两个现象：内置的 GPT 模型在白名单里，所以能显示；本地目录文件会整体替换内置模型列表，删掉 GPT 条目后剩下的自定义模型全部不在白名单里，列表就空了。

## 26.1215 及之后的版本

从 26.1215.5372.0 起，界面代码从 `app.asar` 移到了 `app/resources/webview.asar`（约 447 MB，15337 个文件，都在 `/webview/assets/` 下）。`app.asar` 只剩主进程代码，里面不再有过滤逻辑，所以 `picker_patch.py` 对新版本报 `no site found`。

远程开关 `use_hidden_models` 和白名单 `available_models` 在这个版本里已经不存在。界面目录直接向后端请求 `model/list`（带 `includeHidden: true`），结果再经过两处过滤。

第一处在目录查询里（模块 `Xvtr`），决定哪些模型进入界面目录：

```js
function({additionalAvailableModels:e,apiKeyDaybreakSupported:t,authMethod:n,model:r}){
  let i=r.availableAccessPrograms?.cyber;
  return("apikey"!==n||!!t||null==i||!(i.length>0)||!!i.includes("standard"))
    &&(e?.has(r.model)===!0||"codex-auto-review"!==r.model&&!r.hidden)}
```

第二处在输入框的模型菜单里：

```js
nQ=({hidden:e,model:t})=>!e||nm||ne?.additionalAvailableModels?.has(t)===!0, …, nZ=nV?.filter(({model:e})=>nQ(e))
```

两处都是“模型被标记为 hidden 就不显示”。补丁把两处对 hidden 的判断改成恒为真，替换前后长度相同：

| 位置 | 原文 | 改为 |
|---|---|---|
| 目录查询 | `!r.hidden` | `!0       `（后面补空格） |
| 模型菜单 | `!e||` | `!0||` |

改完后除 `codex-auto-review` 以外的模型都会显示，包括被标成 hidden 的。使用本地目录文件时列表完全由目录文件决定，所以不会多出别的模型。

后端有没有把模型标成 hidden，可以直接问应用自带的 app-server：

```powershell
python -I "$skill\model_list.py" "$res\codex.exe"      # 每个模型一行，例如 MiniMax-M4: hidden=False
```

如果后端返回的 hidden 都是 False，而官方版本的选择器仍然不显示这些模型，原因就不在这两处过滤里，打补丁也解决不了，需要另外分析。

## 完整性校验（26.1215 起）

应用对 asar 文件做两层校验，任何一层对不上，进程都会被直接结束：

1. **文件内容。** asar 头部为每个文件记录了 SHA256（整文件一个，再按 4 MB 分块各一个）。读取文件时核对。
2. **头部本身。** `ChatGPT.exe` 的资源表（类型 `INTEGRITY`，名称 `ELECTRONASAR`）里固定了 `app.asar` 和 `webview.asar` 各自头部的 SHA256。打开 asar 时核对。

所以修改 `webview.asar` 里的内容时，要同时更新头部里这个文件的哈希，以及 `ChatGPT.exe` 资源表里 `webview.asar` 的头部哈希。`patch_webview.py` 一次完成这三处：新旧值长度相同，asar 的文件布局和可执行文件的大小都不变。`verify_asar.py` 用来对整个 asar 做全量核对。

只改代码、不更新校验值时的表现：

- 应用每次启动都在主窗口出现后不到一秒退出，没有报错窗口。
- `%LOCALAPPDATA%\Packages\OpenAI.Codex_2p2nqsd0c76g0\LocalCache\Roaming\Codex\web\Codex\Crashpad\reports` 下每启动一次多一个约 45 MB 的 `.dmp`。
- 日志（`...\LocalCache\Local\Codex\Logs\<年>\<月>`）里主进程的日志只有约 4.5 KB，最后几行停在 `window main frame finished load` 之后。
- `patch_webview.py status` 显示 `state: patched`，但 `header_matches_content` 是 `false`。

## 新版本分析

两个补丁脚本都找不到过滤代码，或者 `patch_webview.py` 报 `NOT RECOGNISED` 时，说明新版本改了代码，或者官方已经修复。用下面的脚本查看新包（都是只读的）：

```powershell
python -I "$skill\asar_probe.py" "$res\webview.asar"      # 头部概要：条目数、带校验值的条目数
python -I "$skill\asar_probe.py" "$res\webview.asar" <字节偏移>   # 某个偏移属于哪个文件
```

然后在 `webview.asar` 里搜索 `hidden`、`additionalAvailableModels`、`model/list` 这几个关键字，找到新的过滤条件。`patch_webview.py` 是按 `"file":"resources\\webview.asar"` 这条记录在 `ChatGPT.exe` 里定位头部哈希的；如果新版本把界面代码移到了别的 asar，这条记录也要跟着改。

判断方法：

- 已经没有“hidden 就不显示”的判断，或者模型菜单调用时传入了包含本地模型的放行集合：官方已修复，不需要补丁。
- 判断还在：按新的代码调整 `patch_webview.py` 里的 `SITES`（锚点、原文、等长的替换文本），先在副本上运行 `status`，确认找到的正是过滤条件，再 `apply`。

## 行不通的做法

- **改配置。** `model`、`model_provider`、`model_catalog_json`、目录文件里的 `visibility` 都不影响这层过滤。它们只决定后端返回什么。
- **直接修改已安装的文件。** 在 Windows 26H2（内部版本 26300）上实测：取得文件所有权、给管理员组加上写权限之后，以管理员身份打开文件写入仍然被拒绝（Win32 错误 5）；当时没有进程占用文件，文件没有只读属性，也没有完整性标签，Defender 的受控文件夹访问是关闭的。系统里加载了 `UCPD` 和 `ahflt` 两个过滤驱动，拦截来自系统对已安装应用包的保护。具体是哪个驱动没有进一步确认，也不应该去绕过。可行的做法是复制出来修改，再重新打包安装。
- **屏蔽远程配置。** issue 里有人通过修改 hosts 文件屏蔽 `ab.chatgpt.com` 并清除本地缓存，让开关保持默认值。这种做法需要管理员权限，而且有人反馈重新登录后失效，因为远程配置还有另一个下发途径。它只适用于还有远程开关的旧版本。
- **只改 asar 里的字节。** 26.1215 起有完整性校验，结果是应用一启动就退出，见上一节。

## 副作用与回滚

- 重新打包的版本用自签名证书签名，安装后在系统里显示为开发者签名（`SignatureKind` 为 `Developer`）。应用标识不变，所以开始菜单、快捷方式、应用数据都保留。
- `ChatGPT.exe` 的资源表被改了 64 个字符（一个 SHA256 值），它原有的 OpenAI 签名随之失效。整个包由本机的补丁证书签名，安装和运行不受影响。
- 证书公钥必须留在 `LocalMachine\TrustedPeople` 里，直到回到官方版本。签名完成后应删除私钥。
- 应用更新会安装官方的新版本，补丁随之失效。
- 回到官方版本：在 Microsoft Store 里更新或修复应用，然后删除不再使用的补丁证书。

## 远程主机上的后端进程

**修改远程的模型配置后，必须重启客户端 Codex 在远程服务器上对应的进程。只重启客户端没有用。** 客户端在服务器上启动的后端进程是常驻的，关闭或重新打开客户端都不会结束它，而模型目录和 `config.toml` 只在这个进程启动时读取一次。

项目在远程 SSH 主机上时，模型列表由远程机器上的 `~/.codex` 决定，本机的配置和补丁都不适用。远程主机上可能同时运行着几个互不相关的 Codex 后端进程：

| 进程 | 由谁启动 | 生命周期 |
|---|---|---|
| `codex app-server --listen unix://` | 桌面客户端，第一次连接该主机时 | 常驻，客户端退出后仍然运行 |
| `codex app-server proxy` | 桌面客户端，每次连接时 | 转发进程，随连接启动，会随后端一起重启 |
| `codex app-server --stdio` | 网页端（例如 codex-webui） | 随网页端自己的服务启动和停止 |

常驻进程不随客户端重启，所以在远程修改配置之后，远程项目下看到的还是旧列表，直到服务器上的这个进程重新启动。网页端和桌面客户端不共用进程，目前两边都不能连接到对方已经启动的后端；修改远程配置后，哪一边需要生效，就重启哪一边在服务器上的进程。

排查时按下面的顺序进行：

1. 读出远程项目下模型菜单里的模型，和远程主机上 `codex debug models` 的输出对比。后者多出来的模型，就是常驻后端没有重新读到的。
2. 在远程主机上查看进程的启动时间和目录文件的修改时间，确认常驻后端是否启动于目录文件修改之前。结束进程之前先看完整的命令行，按上表确认它是桌面客户端使用的那一个，并确认它下面没有正在运行的任务。
3. 让服务器上的常驻后端重新启动。在客户端里对该主机执行“重启连接”，它重启的是远程服务器上的后端进程，而不是客户端，同时会中断那里正在运行的任务。这个入口在界面上的位置没有确认过；找不到时，关闭客户端，在远程服务器上结束常驻的 `codex app-server --listen unix://` 进程，再启动客户端，它会自动重连并启动新的后端。只重启客户端解决不了问题。

2026-12-21 处理过一个这样的例子：远程的目录文件在 01:43 新增了一个模型，网页端的后端在 01:46 启动，能看到 5 个模型；桌面客户端的常驻后端从前一天 04:01 起一直在运行，远程项目下的选择器里仍然只有 4 个模型。结束这个常驻后端并重新启动客户端后，选择器列出了 5 个模型，网页端没有受到影响。

## 相关工具的行为

- **cc-switch** 通过改写 `~/.codex/config.toml` 切换供应商和模型，并生成 `~/.codex/cc-switch-model-catalog.json`。它重写 `config.toml` 时使用自己的供应商模板，手工加的配置会被覆盖。模板保存在 `~/.cc-switch/cc-switch.db` 的 `providers.settings_config` 里。目录文件只在 Codex 启动时读取。
- **cc-switch 里的供应商名称和 Codex 显示的名称是两回事。** Codex 左下角显示的是 `config.toml` 里 `model_providers.<当前供应商>.name`，它来自上面说的模板。在 cc-switch 里只改供应商的名称，模板里的 `name` 不变，Codex 显示的也不会变。
- **cc-switch 为一条供应商记录保存的密钥可能不止一个。** 记录的 `settings_config` 分为 `auth` 和 `config` 两部分：`auth` 是一组密钥（例如 `OPENAI_API_KEY`、`DASHSCOPE_API_KEY`），`config` 是要写入 `config.toml` 的模板。两者可能不一致，模板里 `env_key` 指向的密钥不一定是当前接口地址对应的那个。换过接口地址后请求返回 401 时，先用 curl 逐个验证 `auth` 里的密钥。
- **Codex 读取供应商密钥的顺序**：先读 `env_key` 指定的环境变量，再读 `experimental_bearer_token`。环境变量存在时，它的值优先。
- **Codex CLI** 不经过这层过滤，`/model` 可以列出并切换全部模型，输入后立即生效。
- **修改远程的模型配置后，要重启客户端在远程服务器上对应的进程，只重启客户端没有用。** 远程主机上的项目使用远程机器上的 `~/.codex` 配置，本机的配置和补丁对它不适用。客户端在远程主机上维护一个常驻后端进程（`codex app-server --listen unix://`），每次连接时再启动一个 `codex app-server proxy` 接入它。这个常驻进程在客户端退出后仍然运行，重启客户端不会让它重新读取配置，必须让这个进程重新启动。网页端（例如 codex-webui）使用的是它自己启动的 `codex app-server --stdio` 子进程，两者不共用进程，所以修改远程配置后要分别重启：网页端重启它自己的服务，客户端重启它在远程主机上的常驻后端。详见下一节。

## 来源

- 问题记录与社区分析：openai/codex issue #19694（2026-08-06 关闭）。Windows 上重新打包并自签名的做法来自该 issue 中 2026-07-17 的评论。
- 中文排错文章：https://developer.aliyun.com/article/1745814 。文章发布时 issue 尚未关闭，其中“修复 1 + 修复 4”只能让请求路由到自定义模型，不能让桌面版选择器显示它们。
- 本机实践（旧版本布局）：2026-12-20 在 Windows 26H2、Codex 桌面版 26.727.4816.0 上完成，安装后选择器正常列出自定义模型。
- 本机实践（26.1215 布局）：2026-12-20 在 Windows 26H2、Codex 桌面版 26.1215.5372.2 上完成。第一次重打只改了代码没有更新校验值，应用一启动就退出；用 `patch_webview.py` 同时更新两层校验值后重打，应用稳定运行，模型菜单显示 5 个自定义模型。
