# DeepSeek Harness for Bianbu riscv64

适用于运行 Bianbu 4（`resolute`）的 riscv64 设备。

## 从 Bianbu 社区源安装和升级

### 首次启用社区源

如果已启用 Bianbu 社区源的 `experimental` 分区，可跳过这一步。首次启用时，在终端中复制并执行下面的完整命令。该命令会创建或覆盖 `bianbu-community.sources` 文件。 [Bianbu 软件包托管文档](https://www.spacemit.com/community/document/info?lang=en&nodepath=software%2FSDK%2Fbianbu%2Fdevelopment%2Fdak.md)

~~~bash
sudo tee /etc/apt/sources.list.d/bianbu-community.sources > /dev/null <<'EOF'
Types: deb
URIs: https://archive.spacemit.com/bianbu-community/
Suites: experimental
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/bianbu-archive-keyring.gpg
EOF
~~~

### 防止系统更新时自动降级

部分 Bianbu 4 设备上，系统源旧版的 APT 优先级为 `1100`，社区源新版为 `500`。即使安装时指定了 `/experimental`，后续允许降级的系统更新仍可能换回旧版。详见 [APT 版本选择规则](https://manpages.debian.org/unstable/apt/apt_preferences.5.en.html)。

首次安装前执行一次。已安装社区版或已经被降级的用户也可以直接执行。下面的命令只为 `deepseek-harness` 设置统一的优先级 `500`，让 APT 在依赖满足时选择较新的版本。已有同名文件会保留。

~~~bash
sudo sh -eu <<'SH'
pref=/etc/apt/preferences.d/50-deepseek-harness.pref
if [ ! -e "$pref" ] && [ ! -L "$pref" ]; then
    umask 022
    set -C
    cat > "$pref" <<'EOF'
Package: deepseek-harness
Pin: version *
Pin-Priority: 500
EOF
fi
SH
sudo apt update
apt-cache policy deepseek-harness
~~~

检查“候选”版本。社区版较新时，候选应为社区版。看版本号所在行的优先级，下面的软件源地址行仍可能显示 `1100`。如果候选仍是旧版，请先检查同名文件及其他针对该包的 APT 规则。

### 安装或升级

首次安装或系统已将软件降级时，确认候选版本符合预期后执行以下命令。

~~~bash
sudo apt install deepseek-harness
~~~

以后只升级该软件包时运行以下命令。

~~~bash
sudo apt update
sudo apt install --only-upgrade deepseek-harness
~~~

安装指定版本时，先用 `apt list -a deepseek-harness` 查看可用版本，再运行 `sudo apt install 'deepseek-harness=<版本号>'`，将 `<版本号>` 替换为列表中的目标版本。

## 使用 GitHub 安装包

从 GitHub 安装的版本也可能在系统更新时被降级。请先按[防止系统更新时自动降级](#防止系统更新时自动降级)一节配置 APT。离线设备可跳过 `sudo apt update`，联网后再刷新索引。

设备离线或社区源尚未收录所需版本时，从发布页下载同一版本的 `.deb` 和 `.deb.sha256`，放到同一个目录。安装和升级使用同一条 `apt install` 命令。 [GitHub Releases](https://github.com/leiw5173/deepseek-harness-riscv64-release/releases)

~~~bash
sha256sum -c deepseek-harness_0.2.2.rc.5-5_riscv64.deb.sha256
sudo apt install ./deepseek-harness_0.2.2.rc.5-5_riscv64.deb
~~~

## 启动

在桌面应用菜单的「编程」分类中打开 **DeepSeek Harness**。也可以在终端运行 `dsh-launch` 打开网页，或运行 `dsh --help` 查看命令行用法。

升级前请先完成正在运行的任务。从 `0.3.0~rc.2-2` 起，包管理脚本会记录正在运行的用户服务，后续升级完成后自动恢复，已停止的服务保持停止。升级会使旧网页的登录链接失效，可从「编程」菜单重新打开。

升级时会识别原版 `0.2.2-rc.5` 工作区启动器，沿用原端口和会话目录。新版启动成功后，旧菜单文件备份为 `~/.local/share/applications/deepseek-harness.desktop.workspace-backup`。自定义入口不会被覆盖。可用 `dsh --version` 核对安装版本，用 `systemctl --user status deepseek-harness-web.service` 核对实际运行的服务。
