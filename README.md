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

### 安装或升级

保留包名后的 `/experimental`，即使系统源优先级更高，APT 也会选用社区源中的版本。

~~~bash
sudo apt update
sudo apt install deepseek-harness/experimental
~~~

升级已安装的社区版。

~~~bash
sudo apt update
sudo apt install --only-upgrade deepseek-harness/experimental
~~~

安装指定版本时，先用 `apt list -a deepseek-harness` 查看可用版本，再运行 `sudo apt install 'deepseek-harness=<版本号>'`，将 `<版本号>` 替换为列表中的目标版本。

## 使用 GitHub 安装包

设备离线或社区源尚未收录所需版本时，从发布页下载同一版本的 `.deb` 和 `.deb.sha256`，放到同一个目录。安装和升级使用同一条 `apt install` 命令。 [GitHub Releases](https://github.com/leiw5173/deepseek-harness-riscv64-release/releases)

~~~bash
sha256sum -c deepseek-harness_0.2.2.rc.5-5_riscv64.deb.sha256
sudo apt install ./deepseek-harness_0.2.2.rc.5-5_riscv64.deb
~~~

## 启动

在桌面应用菜单的「编程」分类中打开 **DeepSeek Harness**。也可以在终端运行 `dsh-launch` 打开网页，或运行 `dsh --help` 查看命令行用法。

浏览器版通过 APT 升级。安装完新版后，从应用菜单重新打开 DeepSeek Harness。
