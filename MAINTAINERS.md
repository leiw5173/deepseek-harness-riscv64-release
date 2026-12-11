# 构建与发布维护

## 发布流程

1. GitHub Actions 每天检查上游正式版。手动运行也默认找正式版，如需调试预览版，可显式指定预览渠道、官方标签及 Debian 修订号。
2. 带有 `k3-bridge` 标签的 Linux x64 runner 下载锁文件中的依赖并编译 CLI 与 Web。它将 JavaScript、源码、pnpm 依赖存储和经过摘要核验的 riscv64 工具链打成离线输入包，经 SSH 直接发给 Bianbu K3。
3. K3 离线编译原生扩展，并在隔离的系统目录和包数据库中安装 `.deb`，检查桌面入口、HTTP 页面、前端资源和内置 Node 的 HTTP 客户端。构建账户的专用密钥只允许探测和构建，上传的代码在无网且限制文件访问的环境中运行，验收使用安装在 K3 上的固定脚本。
4. 验收成功后发布 GitHub Release，附带安装包、SHA-256、构建清单和验收日志。预览版标记为 prerelease。上游补丁冲突、编译失败或验收失败会中止发布。

原生扩展也按锁文件版本绑定源码提交。遇到尚未核验的版本时，定时任务会在运行摘要中列出待适配的依赖并跳过构建。手动运行会报错。先核对源码和 ABI，再更新 `scripts/download-inputs.sh` 并在 K3 上验证。旧包重建时应增加 Debian 修订号。若上传中断留下 Release 草稿，检查草稿附件后再发布或清理。

riscv64 包的 `dsh` 启动器设置 `UNDICI_NO_WASM_SIMD=1`，避开 SpacemiT X100 上 Node 24 的 SIMD HTTP 解析问题。K3 验收从实际 Web 进程确认设置生效，再用内置 Node 读取回环网关的响应头和正文。发布任务要求验收日志包含这项检查结果。 [Node.js Issue #67940](https://github.com/nodejs/node/issues/67940)

## 接通构建机

1. 准备一台能访问 GitHub 和 K3 局域网 22 端口的 Linux x64 runner，注册到本仓库并添加 `k3-bridge` 标签。为 runner 用户配置构建专用 SSH 密钥、已核验的 K3 主机密钥和 SSH 别名。确认 `ssh -o BatchMode=yes -o StrictHostKeyChecking=yes <别名> dsh-probe` 返回 `riscv64`。
2. 在 K3 工作区的 `.scratch/github-k3-worker/control/` 安装 `ops/k3-ssh-worker.sh`、`verify-deb.sh` 和 `scripts/check-web.py`。在 K3 账户的 `authorized_keys` 中为专用公钥设置 `restrict` 和指定该脚本绝对路径的 `command`。K3 需提供 Bianbu 4、C/C++ 编译器、`musl-gcc`、Python 3、`patch`、`rsync`、`dpkg` 和支持 `--tmp-overlay` 的 `bwrap`。额外工具链配置放在构建目录的 `build-env.sh`。Koffi 无可用预编译件时需要 CMake 和 Ninja。
3. 把仓库变量 `K3_BUILDER_SSH_HOST` 设为 SSH 别名。首次运行可以指定 `dsh-v0.2.2-rc.5`。变量为空时，手动运行仍可生成离线输入包，供本地传到 K3。

WSL 部署可使用 `ops/dsh-release-runner.service`，在独立的 `dshrelease` 账户下运行。如需代理，可在 `/etc/default/dsh-release-runner` 设置 `http_proxy`、`https_proxy` 和 `no_proxy`。Windows 登录任务使用 `ops/keep-wsl-release.ps1` 保持 Ubuntu 在线，USB 转发可用于现场维护。CI 的 SSH 别名指向 K3 的局域网地址和 22 端口。Windows 需保持已登录且在线，K3 需保持通电并连接可与 runner 互通的局域网。若构建专用公钥已有 `from=` 限制，添加 runner 实际的局域网源地址以允许直连。

使用 `gh workflow run release.yml -f probe_only=true` 在构建机上验证局域网 SSH。该模式只执行板端的 `dsh-probe`。

连接 K3 的执行器用于默认分支上的定时发布和维护者手动触发的发布。外部贡献者的工作流需要批准。审查外部 PR 时，在独立环境中运行其代码。

```bash
gh variable set K3_BUILDER_SSH_HOST --body k3-builder
gh workflow run release.yml -f upstream_tag=dsh-v0.2.2-rc.5 -f channel=preview
gh run watch
```

## 手动构建和验收

可通过 `DSH_NPM_REGISTRY` 选择构建机可访问的 npm 镜像。pnpm 仍按冻结锁文件校验包。设置 `DSH_REGISTRY_CACHE` 后，相同锁文件可复用下载缓存。

可以从 GitHub Actions 下载 `k3-build-inputs`，也可以在有网的 Linux x64 构建机上运行同一个构建脚本。x64 构建机需要 Node.js 24.23.0、Git、curl、Python 3 和带 C 标准库头文件的编译器。

```bash
python3 scripts/discover.py --tag dsh-v0.2.2-rc.5
bash scripts/build-js.sh dsh-v0.2.2-rc.5 9c2670d3bce5275e0d1610272958121af87787bb inputs
```

将 `inputs` 和本仓库的代码传到 K3，在仓库目录运行以下命令。构建和安装测试写入 `out`，无需管理员权限。

```bash
bash scripts/build-riscv64.sh inputs 1 out
set -o pipefail
for deb in out/*.deb; do
  bash verify-deb.sh "$deb" 2>&1 | tee "$deb.verify.log"
done
```

也可以把本地生成的 `inputs` 放到 K3 构建目录下的 `staged/<目录名>`，手动运行工作流时填入 `staged_inputs` 和对应的官方标签。GitHub Actions 会核对标签、提交与摘要，再继续完成 K3 验收和发布。

## 发布配置

发布任务默认使用 GitHub Actions 的工作流令牌，权限为 `contents: write`。发布时核对构建提交仍在默认分支顶端。若分支在构建后推进，从新提交重新运行。仓库策略确实拒绝默认令牌时，可把仅限本仓库且具备 Contents 写权限的发布令牌保存在 `BIANBU_RELEASE_TOKEN`。

`scripts/stage-apt.sh` 可把已验收的包组装成自建软件源的签名 APT 快照。发布时传入签名密钥指纹和独立目标目录。预览包用 `resolute-preview`，正式包用 `resolute`。

### Bianbu 社区软件源

Bianbu 的 `bianbu-community` 软件源接受社区开发者向 `experimental` 上传软件包。上传者在进迭开发者平台登记 GPG 公钥，使用 `debsign` 签署 `.changes`，再用 `dput` 上传。首次提交通常同时包含 Debian 源码包和 riscv64 `.deb`，入库需管理员审核。接收端启用社区软件源后即可用 APT 安装或升级。[Bianbu 软件包托管文档](https://www.spacemit.com/community/document/info?lang=en&nodepath=software%2FSDK%2Fbianbu%2Fdevelopment%2Fdak.md)

`community.yml` 定时选择已通过 K3 验收并由 GitHub Actions 发布的最新正式版。手动运行时可以指定一个已验收的发布标签。它按发布标签取出对应的打包代码，与官方原始源码一起生成 `.dsc`、源码归档、`.changes` 和已验收的 riscv64 `.deb`。正式提交由 `ops/publish-community.ps1` 调用本机 WSL 的 GPG 和 `dput` 完成，签名私钥保存在本机。

```bash
gh workflow run community.yml -f release_tag=dsh-v0.2.2-rc.5-bianbu.4
```

在 Windows 上用 `-RunId` 指定工作流运行编号，并传入 `-Gh` 和 `-Fingerprint` 做签名及模拟上传。GitHub 归档下载较慢时，可用 `-LocalBundle` 指定本机从同一已验收二进制生成的投稿目录。

仓库变量 `BIANBU_COMMUNITY_ENABLED=true` 启用定时准备。Windows 任务 `DeepSeekHarnessBianbuStableUpload` 每 15 分钟调用 `ops/publish-community.ps1 -Upload`，从定时任务取得已验收的正式包，使用本机 WSL 签名，再提交到 Bianbu。它通过 `-StateDirectory` 指定状态目录，该目录的 `enabled` 文件控制真实上传。GitHub Release 的投稿回执记录文件上传情况。收到 Bianbu 审核通过通知后，检查 `experimental` 索引中的版本。

投稿准备按随包分发的 libvips 版本获取已核验的源码归档，将其打入 Debian 的 `orig-vipssources` 组件。归档包含上游构建配方、源码、补丁和 Rust 依赖。首次遇到新版本时，先核验对应源码并登记摘要，也可以用 `DSH_VIPS_SOURCES` 指定匹配的归档做手动准备。使用 `packaging/community/recover-sharp-libvips-sources.py` 可从 v1.3.4 的上游配方归档和 riscv64 构建日志恢复输入文件并生成 SHA-256 清单。 [上游 riscv64 构建日志](https://github.com/lovell/sharp-libvips/actions/runs/36315646015/job/108609814123)

## 许可证

本仓库的原创打包脚本、适配和文档采用 [MIT 许可证](LICENSE)。上游项目和随安装包分发的组件保留各自许可证与版权声明。RC5 的 libvips 对应源码随 GitHub Release 提供。 [源码归档](https://github.com/leiw5173/deepseek-harness-riscv64-release/releases/tag/dsh-v0.2.2-rc.5-bianbu.4)
