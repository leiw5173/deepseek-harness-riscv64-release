# DeepSeek Harness for Bianbu riscv64

适用于运行 Bianbu 4（`resolute`）的 riscv64 设备。

## 安装和升级

从发布页下载同一版本的 `.deb` 和 `.deb.sha256`，放到同一个目录。离线设备可以从另一台电脑下载后复制过来。以下命令使用 `0.2.2~rc.5-4`。 [GitHub Releases](https://github.com/leiw5173/deepseek-harness-riscv64-release/releases)

~~~bash
sha256sum -c deepseek-harness_0.2.2.rc.5-4_riscv64.deb.sha256
sudo apt install ./deepseek-harness_0.2.2.rc.5-4_riscv64.deb
~~~

升级时下载并安装新版安装包。

### 从 Bianbu 社区源安装

软件包进入 Bianbu 社区源后，可以通过 APT 安装或升级。如果还未启用社区源，在 `/etc/apt/sources.list.d/bianbu-community.sources` 中添加以下配置。 [Bianbu 软件包托管文档](https://www.spacemit.com/community/document/info?lang=en&nodepath=software%2FSDK%2Fbianbu%2Fdevelopment%2Fdak.md)

~~~deb822
Types: deb
URIs: https://archive.spacemit.com/bianbu-community/
Suites: experimental
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/bianbu-archive-keyring.gpg
~~~

~~~bash
sudo apt update
sudo apt install deepseek-harness/experimental
~~~

## 启动

在桌面应用菜单的「编程」分类中打开 **DeepSeek Harness**。也可以在终端运行 `dsh-launch` 打开网页，或运行 `dsh --help` 查看命令行用法。
