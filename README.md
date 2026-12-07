# DeepSeek Harness for Bianbu riscv64

这个仓库跟踪 DeepSeek Harness 的官方发布，构建 Bianbu 4（`resolute`）的 riscv64 Debian 安装包。上游源码由发布标签和 Git 提交共同锁定。RISC-V 补丁、桌面启动器及验收流程在此仓库维护。[上游 Releases](https://github.com/deepseek-ai/deepseek-harness/releases)

## 发布流程

1. GitHub Actions 每小时检查官方预览版，每天检查正式版。也可以手动指定官方标签及 Debian 修订号。
2. GitHub 托管的 Linux x64 runner 下载锁文件中的依赖并编译 CLI 与 Web。它将 JavaScript、源码、pnpm 依赖存储和经过摘要核验的 riscv64 工具链打成离线输入包。
3. 带有 `k3-bridge` 标签的 Linux x64 runner 把输入包通过 SSH 发给 Bianbu K3。K3 离线编译原生扩展，并在隔离的系统目录和包数据库中安装 `.deb`，检查桌面入口、HTTP 页面及前端资源。
4. 验收成功后发布 GitHub Release，附带安装包、SHA-256、构建清单和验收日志。预览版标记为 prerelease。上游补丁冲突、编译失败或验收失败会中止发布。

原生扩展也按锁文件版本绑定源码提交。新增版本需要先核对源码和 ABI，再更新 `scripts/download-inputs.sh`。旧包重建时应增加 Debian 修订号。若上传中断留下 Release 草稿，检查草稿附件后再发布或清理。

## 接通构建机

1. 准备一台能访问 GitHub 和 K3 的专用 Linux x64 runner，注册到本仓库并添加 `k3-bridge` 标签。为 runner 用户配置构建专用 SSH 密钥、K3 主机密钥和 SSH 别名。确认 `ssh -o BatchMode=yes -o StrictHostKeyChecking=yes <别名> uname -m` 返回 `riscv64`。
2. K3 需提供 Bianbu 4、C/C++ 编译器、`musl-gcc`、Python 3、`patch`、`rsync`、`dpkg` 和支持 `--tmp-overlay` 的 `bwrap`。额外工具链路径可以写在构建账户的 `~/dsh-builds/build-env.sh`。Koffi 无可用预编译件时需要 CMake 和 Ninja。要验证从指定旧版本升级，可在构建机镜像中装入该旧包及系统依赖。
3. 把仓库变量 `K3_BUILDER_SSH_HOST` 设为 SSH 别名。首次运行可以指定 `dsh-v0.2.2-rc.5`。变量为空时，手动运行仍可生成离线输入包，供本地传到 K3。

如需把 K3 的构建目录放在已有工作区内，用 `K3_BUILDER_WORK_ROOT` 指定相对构建账户家目录的路径。工具链配置 `build-env.sh` 放在该目录下。

```bash
gh variable set K3_BUILDER_SSH_HOST --body k3-builder
gh workflow run release.yml -f upstream_tag=dsh-v0.2.2-rc.5 -f channel=preview
gh run watch
```

## 手动构建和验收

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

发布任务默认使用 GitHub Actions 的工作流令牌，权限为 `contents: write`。如果仓库策略阻止此令牌创建 Release，可把仅限本仓库且具备 Contents 写权限的发布令牌保存在 `BIANBU_RELEASE_TOKEN`。现有验收产物也可以用已登录的 `gh release create` 发布，附上摘要、构建清单和验收日志。

从相应的 GitHub Release 下载 `.deb` 与同名 `.sha256`。离线设备可以先在有网机器下载，再把文件复制到 K3。核对摘要后，可以用 `sudo apt install ./deepseek-harness_<版本>_riscv64.deb` 升级。

GitHub 下载文件名以点代替 Debian 版本中的 `~`。校验文件使用实际下载名，包内版本保留 Debian 的版本排序。

`scripts/stage-apt.sh` 可把已验收的包组装成签名 APT 快照。发布时传入签名密钥指纹和独立目标目录，再将快照上传到发行渠道。预览包用 `resolute-preview`，正式包用 `resolute`。Bianbu 官方渠道需要发行方的仓库发布权限。
