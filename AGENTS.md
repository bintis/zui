# zui 工作规则

没有人类允许，不许更改本文件。设计背景见 Ryn 仓库的 `docs/tasks/plans/ZUI_RENDER_PLAN.md`。接口以本仓库的 `SPEC.md` 为准。

## 必守规则

- zui 是独立的渲染库，许可证 MIT。每个新的第一方文件以下面两行开头（GLSL 文件同样）：

```text
// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
```

- 第一方代码用 Zig，着色器用 GLSL 450。第三方 C 库（Vulkan loader、FreeType）经 `extern` 声明调用，不复制或翻译第三方代码。
- zui 不导入 Ryn 的任何模块，也不导入其他项目的模块。
- 一个线程。没有阻塞等待，没有轮询，没有定时器。时间由调用方传入。
- zui 不解码图片，不解压数据。图片只以像素到达（`SPEC.md` 的 `Pixels`）。
- 代码不写注释。每行不超过 100 字符；过长的行要改写得更短，不折行。每个文件不超过 2000 行。
- 能复用必须复用。没有调用方的功能不写。
- 不用 `git reset`、`git restore`、`git checkout -- <path>`、`git stash`。

## 施工线

- 每条施工线一个分支 `lane/<名称>` 和一个 worktree `/home/bintis/Code/zui-lanes/<名称>`，从 `main` 创建。
- 施工线只写代码并提交。不编译，不运行测试，不测量，不生成 `.spv`。
- 主管（Ryn 的主会话）编译、生成 `.spv`、运行测试，然后合并到 `main`。
- 写代码前读取并应用 Ryn 仓库的 codebase-design skill：`/home/bintis/Code/Ryn/skills/codebase-design/SKILL.md`。
- 不能编译，所以调用任何函数前先读它的声明。
