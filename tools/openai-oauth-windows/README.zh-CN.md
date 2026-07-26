# MoneyPrinterTurbo 公司电脑 OpenAI OAuth 配置

这套脚本用于在 Windows x64 公司电脑上，把 MoneyPrinterTurbo 连接到本机
`openai-oauth`。它不需要管理员权限，也不需要另购 OpenAI API Key。

`openai-oauth` 是第三方开源项目，不是 OpenAI 官方组件。本方案固定使用
`openai-oauth` 2.0.0，并复用当前 Windows 用户标准的 Codex 登录文件；脚本只检查
文件是否存在并把路径交给 `openai-oauth`，不会读取、复制或输出登录内容。
当访问令牌临近过期时，`openai-oauth` 会按 Codex 原有格式刷新同一个
`auth.json`；这可能改变文件哈希，但不会创建或上传凭证副本。

## 一键安装

先按 MoneyPrinterTurbo 原项目说明完成 Python、FFmpeg 和基础依赖安装，然后在
MoneyPrinterTurbo 根目录打开 PowerShell：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\tools\openai-oauth-windows\setup.ps1 -MoneyPrinterRoot (Get-Location).Path
```

默认行为：

- 优先使用电脑已有的 Node.js 20 或更高版本；没有时下载并校验免安装版 Node.js；
- 把运行依赖装到 MoneyPrinterTurbo 同级的 `openai-oauth` 文件夹；
- 有标准 Codex 登录时直接复用，没有时打开浏览器完成登录；
- 只监听 `127.0.0.1`；
- 优先使用端口 `10531`，被其他程序占用时自动选择 `10532` 至 `10550`；
- 检查未授权、恶意网页来源和超大请求均会被拒绝；
- 查询当前账号模型并验证固定中文回复；
- 备份并自动更新 MoneyPrinterTurbo 的 `config.toml`。

默认模型为 `gpt-5.6-sol`，思考深度为 `xhigh`。可以在安装时修改：

```powershell
.\tools\openai-oauth-windows\setup.ps1 `
  -MoneyPrinterRoot (Get-Location).Path `
  -Model "gpt-5.6-sol" `
  -ReasoningEffort "high"
```

思考深度可选：`auto`、`low`、`medium`、`high`、`xhigh`、`max`、`ultra`。

## 日常使用

安装完成后，照常启动 MoneyPrinterTurbo。网关不会安装持续安全监控，不会拖慢
视频生成；防泄露扫描仅在明确执行扫描脚本时运行。

假设 MoneyPrinterTurbo 和 `openai-oauth` 是同级目录，可用以下命令管理网关：

```powershell
$oauthRoot = Join-Path (Split-Path -Parent (Get-Location).Path) "openai-oauth"

.\tools\openai-oauth-windows\status.ps1 -InstallRoot $oauthRoot
.\tools\openai-oauth-windows\start.ps1 -InstallRoot $oauthRoot
.\tools\openai-oauth-windows\stop.ps1 -InstallRoot $oauthRoot
```

重新登录：

```powershell
.\tools\openai-oauth-windows\login.ps1 -InstallRoot $oauthRoot -Force
```

重新执行完整检查：

```powershell
.\tools\openai-oauth-windows\verify.ps1 `
  -InstallRoot $oauthRoot `
  -Online `
  -ChineseResponse
```

## 常见问题

- **10531 被占用**：无需手动改端口，安装脚本会选择备用端口并同步写入
  MoneyPrinterTurbo。
- **浏览器登录失败**：关闭旧登录页面，执行上面的强制重新登录命令。
- **模型不可用**：重新运行完整检查查看账号是否返回模型列表；也可以用 `-Model`
  指定当前账号可用的模型。
- **重启后打不开**：先运行 `status.ps1`；显示停止时再运行 `start.ps1`。
- **需要换电脑**：每台电脑都要单独完成浏览器登录。本机生成的代理密钥不能拿到
  另一台电脑直接使用。

## 绝不会上传的内容

公开仓库只保存通用脚本和说明，不保存或提交：

- Codex `auth.json`；
- 本机网关配置和代理密钥；
- Node 运行时、依赖、日志和 PID 文件；
- MoneyPrinterTurbo `config.toml` 及其备份；
- 真实用户目录、公司内网地址、代理地址或访问令牌。

发布前可以手动运行：

```powershell
.\tools\openai-oauth-windows\scan-before-publish.ps1 -RepositoryRoot (Get-Location).Path
```

脚本只报告规则、文件和行号，不打印匹配到的密钥内容。
