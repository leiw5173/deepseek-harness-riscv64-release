# 由 GitHub Actions 触发 WSL 签名投稿

- 日期：2026-12-11
- 主题：Bianbu riscv64 发布
- 状态：采用
- 关联：[工作流](../../../.github/workflows/community.yml) · [签名服务](../../../ops/bianbu-publisher.py)

## 背景与证据

GitHub 原先只准备投稿产物。Windows 任务每 15 分钟轮询成功运行，并调用 WSL 签名上传。这使一次发布经过两个独立的调度器。RC.5 修复包已有 FTP 回执和 Bianbu 审核接收记录，可用于验收新的触发链路。

## 决定

GitHub Actions 负责定时触发。WSL 的本地服务从 GitHub 下载通过准备任务的产物，核对运行来源、包版本和摘要，再访问 root 持有的签名密钥。GitHub 托管任务验证上传回执的签名并附加回执。Alpha 包不进入流程，Beta、RC 和无后缀版本按已发布的官方标签跟进。

## 考虑过的方案

把私钥放入 GitHub Secrets 可在托管 runner 完成签名，但会改变签名密钥的持有边界。沿用 Windows 轮询会保留第二个定时触发点。

## 代价与后续

WSL 仍需在线。FTP 的接收结果不明确时，服务保留本机待核对记录，暂停对同一版本重传。手动联调走签名和模拟上传，已入库的包可以用于确认去重。
