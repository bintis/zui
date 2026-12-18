# PR 6 test record

PR 6：bintis/zui，分支 lane/mobile，head e00910d。base 提交：未测。
标题：未测。

## 改动

- Vulkan 表面：iOS（MoltenVK）和 Android（VK_KHR_android_surface）。
- Canvas.attach 和 Canvas.detach。
- 手机交换链：3 张 FIFO 图像。
- 动态渲染：Vulkan 1.1 和 1.2 设备，通过扩展提供。
- 每个 draw 的实例基址，作为 push constant。
- 脏区上限 32。
- Vulkan 失败的单次警告日志。
- fn open 拆分为 createDevice（R4.3）。

## 审查

- 主会话读完整 diff。
- 未发现阻塞缺陷。
- gpu.failedOnce 和 gpu.checked 都限制重复的警告行。两者作用不同：前者限制前 8 个不同的失败，后者处理一次调用结果的变化。接受。

## 构建与检查

- zui 单元测试（zig build test）：131/131 测试通过。
- zui zig build check：未测。

## 基线与轮次

- main 对照：未测。
- 分支黑盒轮次：未测。用户于 2026-12-18 停止轮次，并下令直接合并（"别跑了 冲突解决掉 直接合并 但是zui和zui kit的仓库测试一下"）。
- 定时账本轮：未测。
- 手机设备测量：未测。
- Review 与合并批准：主会话完整审查见上。合并批准为用户于 2026-12-18 的直接合并命令。

## 比较

| Tool check | main | branch | verdict |
|---|---|---|---|
| Tool check | no defect fixed | feature PR, no black-box round | equal |

## 结论

本 PR 不修复缺陷。没有黑盒轮次。比较结果为 equal。
