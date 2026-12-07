# DeepSeek Harness for Bianbu riscv64

这个仓库跟踪 DeepSeek Harness 的官方发布，构建 Bianbu 4（`resolute`）的 riscv64 Debian 安装包。上游源码由发布标签和 Git 提交共同锁定。RISC-V 补丁、桌面启动器及验收流程在此仓库维护。[上游 Releases](https://github.com/deepseek-ai/deepseek-harness/releases)

## 发布流程

1. GitHub Actions 每小时检查官方预览版，每天检查正式版。也可以手动指定官方标签及 Debian 修订号。
2. 带有 `k3-bridge` 标签的 Linux x64 runner 下载锁文件中的依赖并编译 CLI 与 Web。它将 JavaScript、源码、pnpm 依赖存储和经过摘要核验的 riscv64 工具链打成离线输入包，经 SSH 直接发给 Bianbu K3。
3. K3 离线编译原生扩展，并在隔离的系统目录和包数据库中安装 `.deb`，检查桌面入口、HTTP 页面及前端资源。构建账户的专用密钥只允许探测和构建，上传的代码在无网且限制文件访问的环境中运行，验收使用安装在 K3 上的固定脚本。
4. 验收成功后发布 GitHub Release，附带安装包、SHA-256、构建清单和验收日志。预览版标记为 prerelease。上游补丁冲突、编译失败或验收失败会中止发布。

原生扩展也按锁文件版本绑定源码提交。新增版本需要先核对源码和 ABI，再更新 `scripts/download-inputs.sh`。旧包重建时应增加 Debian 修订号。若上传中断留下 Release 草稿，检查草稿附件后再发布或清理。

## 接通构建机

1. 准备一台能访问 GitHub 和 K3 的 Linux x64 runner，注册到本仓库并添加 `k3-bridge` 标签。为 runner 用户配置构建专用 SSH 密钥、K3 主机密钥和 SSH 别名。确认 `ssh -o BatchMode=yes -o StrictHostKeyChecking=yes <别名> dsh-probe` 返回 `riscv64`。
2. 在 K3 工作区的 `.scratch/github-k3-worker/control/` 安装 `ops/k3-ssh-worker.sh`、`verify-deb.sh` 和 `scripts/check-web.py`。在 K3 账户的 `authorized_keys` 中为专用公钥设置 `restrict` 和指定该脚本绝对路径的 `command`。K3 需提供 Bianbu 4、C/C++ 编译器、`musl-gcc`、Python 3、`patch`、`rsync`、`dpkg` 和支持 `--tmp-overlay` 的 `bwrap`。额外工具链配置放在构建目录的 `build-env.sh`。Koffi 无可用预编译件时需要 CMake 和 Ninja。
3. 把仓库变量 `K3_BUILDER_SSH_HOST` 设为 SSH 别名。首次运行可以指定 `dsh-v0.2.2-rc.5`。变量为空时，手动运行仍可生成离线输入包，供本地传到 K3。

WSL 部署可使用 `ops/dsh-release-runner.service`，在独立的 `dshrelease` 账户下运行。如需代理，可在 `/etc/default/dsh-release-runner` 设置 `http_proxy`、`https_proxy` 和 `no_proxy`。Windows 登录任务使用 `ops/keep-wsl-release.ps1` 保持 Ubuntu 在线，并为同一块 USB 开发板恢复 `127.0.0.1:2222` 的 SSH 转发。Windows 需保持已登录且在线，K3 需保持通电和连线。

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

## 发给用户

发布任务默认使用 GitHub Actions 的工作流令牌，权限为 `contents: write`。发布时核对构建提交仍在默认分支顶端。若分支在构建后推进，从新提交重新运行。仓库策略确实拒绝默认令牌时，可把仅限本仓库且具备 Contents 写权限的发布令牌保存在 `BIANBU_RELEASE_TOKEN`。

从相应的 GitHub Release 下载 `.deb` 与同名 `.sha256`。离线设备可以先在有网机器下载，再把文件复制到 K3。核对摘要后，可以用 `sudo apt install ./deepseek-harness_<版本>_riscv64.deb` 升级。

GitHub 下载文件名以点代替 Debian 版本中的 `~`。校验文件使用实际下载名，包内版本保留 Debian 的版本排序。

`scripts/stage-apt.sh` 可把已验收的包组装成自建软件源的签名 APT 快照。发布时传入签名密钥指纹和独立目标目录。预览包用 `resolute-preview`，正式包用 `resolute`。

### Bianbu 社区软件源

Bianbu 的 `bianbu-community` 软件源接受社区开发者向 `experimental` 上传软件包。上传者在进迭开发者平台登记 GPG 公钥，使用 `debsign` 签署 `.changes`，再用 `dput` 上传。首次提交通常同时包含 Debian 源码包和 riscv64 `.deb`，入库需管理员审核。接收端启用社区软件源后即可用 APT 安装或升级。[Bianbu 软件包托管文档](https://www.spacemit.com/community/document/info?lang=en&nodepath=software%2FSDK%2Fbianbu%2Fdevelopment%2Fdak.md)

当前工作流发布到私有 GitHub Releases。接入社区软件源需要补齐 Debian 源码包与 `.changes` 产物，并配置已登记的签名密钥和上传步骤。
