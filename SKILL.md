---
name: codex-desktop-model-picker-patch
description: 诊断并修复 Codex 桌面版（Windows 上的 ChatGPT / Codex 应用，MSIX 包 OpenAI.Codex，旧版包名 OpenAI.CodexBeta）模型选择器不显示自定义模型的问题，并在应用更新后重新打补丁、打包、签名和安装。只要用户提到 Codex 桌面版、Codex Desktop、Codex app、ChatGPT 应用的模型选择器为空、看不到 cc-switch 或 model_catalog_json 里配置的模型、更新后模型又不见了、只显示 GPT，打完补丁后应用一启动就退出或闪退，或者要求重新打包、签名 Codex 的 MSIX，就使用本 skill，即使用户没有说“补丁”两个字。Use whenever the Codex desktop app's model picker on Windows is empty or hides custom-provider models, when the app quits right after startup following a patch, or when the patch has to be re-applied after an app update.
---

# Codex 桌面版模型选择器补丁（Windows）

Codex 桌面版的界面在显示模型列表之前会先过滤一遍：未登录 OpenAI 账号时，不在允许范围内的模型直接被丢弃，即使后端已经正确返回了 `model_catalog_json` 里的模型（openai/codex#19694）。这是界面代码的问题，改 `config.toml`、换 cc-switch 都无效。修复办法是修改应用包里的界面代码，再重新打包、自签名、安装。应用每次更新都会覆盖补丁，需要重做一遍。

补丁的位置随版本变过一次，先弄清楚手上的版本属于哪一种：

| 应用版本 | 界面代码的位置 | 补丁脚本 |
|---|---|---|
| 26.1215 及之后（在 26.1215.5372.2 上验证） | `app\resources\webview.asar`，带完整性校验 | `patch_webview.py`，同时更新两层校验值 |
| 旧版（在 26.727.4816.0 上验证） | `app\resources\app.asar` | `picker_patch.py` |

从 26.1215 起，应用会校验 asar 文件的内容。只改代码而不更新校验值，应用会在启动时直接退出，见下面“打完补丁后一启动就退出”。原理、代码位置和新版本的分析方法见 [references/how-the-filter-works.md](references/how-the-filter-works.md)，只有在脚本报告找不到过滤代码或校验不一致时才需要读它。

## 先确认确实需要补丁

依次执行三项检查，前两项任一不通过就不是选择器补丁能解决的问题。

```powershell
$pkg = Get-AppxPackage OpenAI.Codex                 # 旧版本的包名是 OpenAI.CodexBeta
$skill = "$env:USERPROFILE\.agents\skills\codex-desktop-model-picker-patch\scripts"
$res = "$($pkg.InstallLocation)\app\resources"

# 1) 后端能否列出模型（用应用自带的 codex，版本与应用一致）
& "$res\codex.exe" debug models

# 2) 已安装的包是官方版还是重新打包过的版本
$pkg | Select-Object Version, SignatureKind         # Store = 官方版；Developer = 重新打包过的版本

# 3) 过滤代码是否还在、补丁是否完整。两个脚本各运行一次，只有一个能识别当前版本
python -I "$skill\picker_patch.py" status --file "$res\app.asar"
python -I "$skill\patch_webview.py" status --asar "$res\webview.asar" --exe "$($pkg.InstallLocation)\app\ChatGPT.exe"
```

| 结果 | 含义 | 下一步 |
|---|---|---|
| 第 1 步没有列出模型或报错 | 配置问题（供应商、目录文件、密钥） | 先修配置，不要打补丁 |
| `SignatureKind` 是 Store，`patch_webview.py status` 里两处都是 `original`（旧版本：`picker_patch.py` 显示 `original`） | 官方版本，过滤代码还在 | 按下面流程打补丁 |
| `SignatureKind` 是 Developer，`patch_webview.py status` 末尾是 `"ok": true`（旧版本：`picker_patch.py` 显示 `patched`） | 补丁完整 | 选择器如果仍然不对，问题在别处，重新检查配置 |
| `SignatureKind` 是 Developer，`patch_webview.py status` 里有 `false` | 打过补丁但校验值没有更新，应用会一启动就退出 | 用 `patch_webview.py` 重打 |
| 两个脚本都找不到过滤代码 | 新版本改了代码，或官方已经修复 | 读 references/how-the-filter-works.md 的“新版本分析” |

## 重新打补丁（26.1215 及之后）

整个过程约 5 分钟，其中打包约 2 分钟。开始前向用户说明下面四件事并取得同意，除非用户已明确要求这样做：会把一张自签名证书加入本机的“受信任的人”存储（复用已有证书时不需要）；会用自签名版本覆盖安装当前应用；会修改 `ChatGPT.exe` 里的一个校验值，它原有的 OpenAI 签名随之失效；期间应用会被关闭并重启。`~/.codex` 下的配置和会话不受影响。

前置条件：装有 Windows SDK 的 `makeappx.exe` 和 `signtool.exe`（`repack.ps1 -ValidateOnly` 可以顺便检查）；信任新证书需要管理员权限。从 Git Bash 调用这些脚本时加上 `MSYS_NO_PATHCONV=1`，否则以 `/` 开头的参数会被改写成路径。

```powershell
$work = "$env:LOCALAPPDATA\CodexDesktopPatch"
$build = "$work\build-$(Get-Date -Format 'yyyyMMdd-HHmmss')"   # 每次用新的输出目录
$copy = "$work\pkg"
if (Test-Path $copy) { Remove-Item $copy -Recurse -Force }      # 不要在上一轮的副本上叠加

# 1. 复制安装目录到可写位置（1.9 GB）。不要直接修改 WindowsApps 里的文件，见“注意”
robocopy.exe $pkg.InstallLocation $copy /E /R:1 /W:1 /NFL /NDL /NP /NJH   # 退出码小于 8 即成功

# 2. 备份原始文件，然后打补丁。apply 修改 JS 内容，并更新 webview.asar 头部和 ChatGPT.exe 里对应的校验值
$resCopy = "$copy\app\resources"
Copy-Item "$resCopy\webview.asar" "$work\webview.asar.orig"
python -I "$skill\patch_webview.py" apply --asar "$resCopy\webview.asar" --exe "$copy\app\ChatGPT.exe"   # 期望：content edits applied: 2，"ok": true
python -I "$skill\verify_asar.py" "$resCopy\webview.asar"                                                  # 期望：0 mismatches

# 3. 重新打包并签名。版本号末位自动加 1，证书主题取自清单里的 Publisher
powershell -NoProfile -ExecutionPolicy Bypass -File "$skill\repack.ps1" -PackageRoot $copy -WorkDir $build
$info = Get-Content "$build\build-info.json" -Raw | ConvertFrom-Json

# 4. 信任签名证书。上一步输出 created signing certificate 时才需要（会弹出管理员确认）；输出 reusing signing certificate 时跳过
if (-not (Test-Path "Cert:\LocalMachine\TrustedPeople\$($info.thumbprint)")) {
  Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass',
    '-File',"$skill\trust_cert.ps1",'-CerPath',$info.cer,'-LogPath',"$build\trust.log"
  Get-Content "$build\trust.log"                               # 应显示 imported into LocalMachine\TrustedPeople
}

# 5. 关闭应用并作为升级安装。关闭前确认应用里没有正在运行的任务
powershell -NoProfile -ExecutionPolicy Bypass -File "$skill\close_app.ps1" -PackageName OpenAI.Codex
powershell -NoProfile -ExecutionPolicy Bypass -File "$skill\install.ps1" -MsixPath $info.msix   # 期望第一行 INSTALLED

# 6. 校验并启动
$pkg = Get-AppxPackage OpenAI.Codex
python -I "$skill\patch_webview.py" status --asar "$($pkg.InstallLocation)\app\resources\webview.asar" --exe "$($pkg.InstallLocation)\app\ChatGPT.exe"   # 期望 "ok": true
[xml]$manifest = Get-Content "$($pkg.InstallLocation)\AppxManifest.xml" -Raw
$appId = @($manifest.Package.Applications.Application)[0].Id     # 清单里有多个应用条目，主应用是第一个（Id 为 App）
explorer.exe "shell:AppsFolder\$($pkg.PackageFamilyName)!$appId"

# 7. 收尾：删除证书私钥（公钥证书必须保留，已安装的应用包由它签名）
Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($info.thumbprint)" -DeleteKey -Force
Remove-Item $copy -Recurse -Force                              # 确认选择器正常后再删，约 1.9 GB
```

如果第 5 步安装失败并提示证书链不受信任，给 `trust_cert.ps1` 加上 `-Root` 参数重新执行第 4 步（把证书同时加入“受信任的根证书”），再安装。现有应用在安装失败时保持不变。

启动命令里的应用 ID 要取清单里的第一个条目。直接把 `Applications.Application.Id` 拼进命令会得到“App Skydive CodexChromeNativeHost CodexCoreCommandRunner”这样的无效 ID，`explorer.exe` 不会报错，只是什么也不启动。

## 旧版本（过滤代码在 app.asar）

流程相同，只有三处不同：第 2 步备份并修改的是 `app\resources\app.asar`，命令为 `python -I "$skill\picker_patch.py" apply --file <app.asar 的副本>`，期望输出 `2 site(s), state: patched`；第 6 步用 `picker_patch.py status --file <app.asar>` 校验；不需要改动 `ChatGPT.exe`。

## 验证

- **文件**：第 6 步的 `status` 输出 `"ok": true`。
- **启动**：应用进程持续运行，`%LOCALAPPDATA%\Packages\OpenAI.Codex_2p2nqsd0c76g0\LocalCache\Roaming\Codex\web\Codex\Crashpad\reports` 下没有新增 `.dmp`，日志里 `method=model/list` 的请求都没有错误。日志在 `%LOCALAPPDATA%\Packages\<包名>_\LocalCache\Local\Codex\Logs` 下，按 UTC 日期分文件夹。
- **界面**：输入框右下角的模型按钮显示的是目录里的模型。可以用随附的脚本通过 Windows 界面自动化接口查看，不需要桌面操作能力：

```powershell
# 只读。第一次运行通常只能看到十几个标题栏元素，隔几秒再运行一次，网页内容才会出现
powershell -NoProfile -ExecutionPolicy Bypass -File "$skill\uia_dump.ps1" -NamePattern '<模型名的一部分>'
# 展开模型菜单，列出随菜单出现的元素，然后收起。按钮名称是“模型名 推理强度”，例如 MiniMax-M4 Max
powershell -NoProfile -ExecutionPolicy Bypass -File "$skill\uia_menu.ps1" -NamePattern '<模型名的一部分>'
```

`uia_menu.ps1` 的输出里有一条 `Text`，名称形如 `MiniMax-M4 Max，第 5 项，共 5 项。`，其中的项数就是模型菜单里的模型数量。这个菜单只在鼠标按下时才展开，通过自动化接口的“展开”操作打不开，所以脚本是把鼠标按下的消息直接投递给应用窗口，不移动光标，也不切换前台窗口。它只在应用窗口可见时可用：窗口被关闭到托盘时脚本报告 `NO WINDOW`，用第 6 步的启动命令把窗口调出来即可；按钮位置被其他窗口遮住时脚本会自动放弃。用户正在应用里操作时不要运行它，请用户自己点开模型按钮确认。

## 打完补丁后一启动就退出

26.1215 起，应用对 asar 文件做了两层校验：`webview.asar` 头部记录着每个文件的 SHA256，`ChatGPT.exe` 里又固定了 asar 头部本身的 SHA256，任何一层对不上，进程都会被直接结束，没有报错窗口。表现为应用每次启动都在主窗口出现后不到一秒退出，并且每启动一次就在 Crashpad 的 `reports` 目录下多一个约 45 MB 的 `.dmp`。

遇到这种情况先运行 `patch_webview.py status`：显示 `state: patched` 而校验结果是 `false`，说明有人只改了代码没有更新校验值。用 `patch_webview.py apply` 重打即可，它会同时修改代码和两层校验值。

## 注意

- **不要直接修改 `C:\Program Files\WindowsApps` 里的已安装文件。** 在 Windows 26H2（内部版本 26300）上，即使取得所有权并放开权限，系统过滤驱动仍然拒绝写入；不要再在这条路上花时间。
- **应用更新会覆盖补丁。** Microsoft Store 安装新版本后，选择器会再次变空，重做上面的流程即可。新版本的过滤代码位置可能不同，以 `patch_webview.py` 和 `picker_patch.py` 的结果为准。
- **回到官方版本**：在 Microsoft Store 里更新或修复应用，然后删除不再使用的补丁证书。证书导入“受信任的人”存储后不再保留友好名称，要按证书主题查找，主题就是清单里的 Publisher：

  ```powershell
  $publisher = ([xml](Get-Content "$(Get-AppxPackage OpenAI.Codex).InstallLocation\AppxManifest.xml" -Raw)).Package.Identity.Publisher
  Get-ChildItem Cert:\LocalMachine\TrustedPeople | Where-Object Subject -eq $publisher   # 保留最新一次 build-info.json 里 thumbprint 对应的那一张，其余删除
  ```

  删除需要管理员权限。补丁证书过期时间设为 3 年。
- **每次重打都会生成新证书**（私钥在上次收尾时已删除），所以第 7 步之后同样要清理旧证书。私钥还在时会复用原来的证书，这时不需要管理员权限。
- **cc-switch 会重写 `~/.codex/config.toml`。** 它按自己的供应商模板重写整个文件，手工加的 `requires_openai_auth = false`、`experimental_bearer_token` 等会被覆盖。要让设置持久，应改 cc-switch 里的供应商配置。它生成的模型列表文件 `cc-switch-model-catalog.json` 只在 Codex 启动时读取，更新模型后需要重启应用。
- **应用左下角显示的供应商名称**来自 `config.toml` 里 `model_providers.<当前供应商>.name`，在 cc-switch 里给供应商改名字不会改变它。cc-switch 把要写入的配置模板保存在 `~/.cc-switch/cc-switch.db` 的 `providers.settings_config` 里，每次应用供应商时整份写入 `config.toml`。所以改名要两处一起改：`config.toml` 里的 `name`，以及数据库里这条供应商记录的模板，否则下次切换供应商就会被改回去。改完重启应用才会显示新名称。
- **选择器里有模型，但发送请求报 `401 Unauthorized: Consumer authentication failed`。** 这是密钥的问题，和补丁无关：供应商读取的密钥不是网关认的那一个。先用 curl 带上每个候选密钥请求 `<base_url>/models`，找出被接受的那个。候选密钥有两个来源：`env_key` 指向的环境变量，以及 cc-switch 为这个供应商保存的记录（`providers.settings_config` 的 `auth` 部分）。然后让供应商配置直接使用被接受的密钥：把 `env_key = "…"` 这一行换成 `experimental_bearer_token = "<密钥>"`。Codex 先读 `env_key` 指向的环境变量，再读 `experimental_bearer_token`，所以 `env_key` 这一行必须去掉。`config.toml` 和 cc-switch 的模板都要改，改完重启应用。验证时在一个空目录里运行：

  ```powershell
  & "$res\codex.exe" exec --skip-git-repo-check "Reply with exactly: OK"
  ```
- **关闭应用前先确认没有进行中的任务。** 应用可能被关闭到托盘，窗口不见了但进程还在。看日志目录里最近几分钟有没有新的写入：只有 `refresh_remote_control_started` 之类的定时记录时可以放心重启。
- **修改远程的模型配置后，必须重启客户端 Codex 在远程服务器上对应的进程，只重启客户端没有用。** 在远程 SSH 主机的项目里，模型列表来自那台机器上的 `~/.codex`，本机的配置和补丁不适用于它。客户端会在远程服务器上启动一个常驻的后端进程（`codex app-server --listen unix://`），关闭或重启客户端都不会结束它，而模型目录和 `config.toml` 只在这个进程启动时读取一次。所以在远程改了配置之后，远程项目下看到的仍是旧列表，直到服务器上的这个进程重新启动。让它重新启动有两种办法：在客户端里对该主机执行“重启连接”，它重启的是服务器上的进程而不是客户端，并且会中断那台主机上正在运行的任务；或者关闭客户端，在远程服务器上结束这个常驻进程（先确认它下面没有正在运行的任务），再启动客户端，它会自动重连并启动新的后端。网页端（例如 codex-webui）在服务器上使用的是另一个进程，要单独重启。远程上的 `codex debug models` 能列出模型、客户端却看不到时，就是这个原因。排查步骤见 references/how-the-filter-works.md 的“远程主机上的后端进程”。

## 脚本

| 文件 | 作用 | 是否需要管理员 |
|---|---|---|
| `scripts/patch_webview.py` | 26.1215 及之后的补丁：修改 `webview.asar` 里的两处过滤代码，并更新 asar 头部和 `ChatGPT.exe` 里的校验值（`status` / `apply`），只改副本 | 否 |
| `scripts/verify_asar.py` | 对整个 asar 做全量核对，列出哈希与头部记录不符的文件 | 否 |
| `scripts/picker_patch.py` | 旧版本的补丁：按代码形状定位 `app.asar` 里的过滤条件并翻转比较符（`status` / `apply` / `restore`） | 否 |
| `scripts/repack.ps1` | 清理安装时生成的文件、版本号加一、打包、建证书并签名；`-ValidateOnly` 只检查 | 否 |
| `scripts/close_app.ps1` | 正常关闭应用窗口，关不掉时结束其进程 | 否 |
| `scripts/trust_cert.ps1` | 把证书公钥加入 `LocalMachine\TrustedPeople` | 是 |
| `scripts/install.ps1` | 作为升级安装新包并输出安装后的包状态 | 否 |
| `scripts/uia_dump.ps1` | 只读列出应用窗口里名称匹配的界面元素 | 否 |
| `scripts/uia_menu.ps1` | 展开模型菜单并列出其中的元素，然后收起 | 否 |
| `scripts/asar_probe.py` | 查看 asar 头部的概要，以及某个字节偏移属于哪个文件；分析新版本时使用 | 否 |
| `scripts/model_list.py` | 向应用自带的 app-server 查询 `model/list`，列出每个模型的 `hidden` 标记 | 否 |

## 各步骤耗时

| 步骤 | 耗时 | 说明 |
|---|---|---|
| 复制安装目录 | 约 12 秒 | 1.9 GB |
| 打补丁并全量核对 | 约 15 秒 | 改两处代码，重算两个文件的哈希，再核对 15337 个文件 |
| 打包并签名 | 约 2 分钟 | `makeappx` 压缩是瓶颈，输出约 816 MB |
| 关闭应用并安装 | 约 20 秒 | 安装本身 |
| 合计 | 约 3 到 5 分钟 | |
