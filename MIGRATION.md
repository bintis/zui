# ZUI 桌面渲染迁移

现有调用方继续使用原来的构建方式。`auto` 是默认值，只编译 `src/`，与没有本功能的版本相同。
新的渲染代码在 `desktop/`。只有显式选择 `vulkan`、`d3d11`、`d3d12` 或 `ca` 才编译它，四者都处于实验阶段。
每个构建只有一个后端。切换时关闭旧画布，用另一份构建重新打开窗口目标。

## 在应用里选择

旧的 `b.dependency("zui", .{ .target = target, .optimize = optimize })` 仍然有效。
下面的代码放在应用的 `build` 函数中。`app` 是应用根模块。多个依赖应共用同一实例。

```zig
const Backend = enum { auto, vulkan, d3d11, d3d12, ca };
const backend = b.option(Backend, "backend", "ZUI backend") orelse .auto;
const dep = b.dependency("zui", .{
    .target = target,
    .optimize = optimize,
    .backend = backend,
});
app.addImport("zui", dep.module("zui"));
```

| 目标 | 构建参数 | `Surface.display` | `Surface.window` |
| --- | --- | --- | --- |
| Linux Wayland | `-Dbackend=vulkan` | wl_display | wl_surface |
| Windows | `-Dbackend=vulkan`、`-Dbackend=d3d11` 或 `-Dbackend=d3d12` | HINSTANCE | HWND |
| macOS 对照 | `-Dbackend=vulkan` | 宿主对象 | CAMetalLayer |
| macOS 实验 | `-Dbackend=ca` | NSView | 父 CALayer |

Android 和 iOS 维持 Vulkan 和 MoltenVK。编译时会拒绝错误的目标组合。
在命令行给应用传参时，应用需要像上例一样把选项继续传给依赖。
直接导入 `desktop/root.zig` 的仓库内宿主用 `-Dnative-renderer=true` 选择系统后端。
它在 Windows 上是 Direct3D 11，在 macOS 上是 Core Animation。再加 `-Dd3d12=true` 时使用 Direct3D 12。
发布消费者使用包模块，以便构建脚本配置平台依赖。所有特性开关仍由根模块的
`zui_features` 指定。

- Windows 的 Direct3D 构建从系统加载 Direct3D 和 DXGI。
  用普通 HWND 创建不透明窗口。使用 `WS_EX_NOREDIRECTIONBITMAP` 时用
  DirectComposition 预乘合成。需要透明时，准备后检查 `capabilities().transparent`。
  若不支持，应用应停止该窗口的迁移，不应假定客户区透明。
  透明子窗口应使用没有背景刷且不自行绘制底色的窗口类。若要显示父窗口的内容，
  父窗口需要绘制覆盖该子窗口的区域。检查两种已知底色下的系统合成结果。
  画布读回和 `Frame.clear` 不能验证最终可见的底色。
  在客户区或 DPI 变化时传入最新物理尺寸和缩放调用 `resize`。
  尺寸不一致时只显示左上对齐的交集。
  最小化时调用 `setVisible(false)` 或传入零尺寸。恢复时通知可见并更新尺寸。
  库在准备交换链时读取窗口状态，宿主负责后续窗口事件。
- macOS 原生构建链接 QuartzCore、IOSurface、CoreGraphics、CoreFoundation 和 objc。
  在主线程上提供父层，窗口布局、背景与输入由宿主管理。保持宿主对象有效到解绑或关闭。
  ZUI 只管理自己的子树。窗口的 backing scale 变化时传入新的物理宽高及缩放。
- `vulkan`、`d3d11` 和 `d3d12` 需要 Vulkan 头文件。可设置 `ZUI_VULKAN_INCLUDE`。Linux 使用系统 FreeType。
  Windows 和 macOS 可以通过 `ZUI_FREETYPE` 指定包含 `lib/libfreetype.a`、
  `lib/libbrotlidec.a` 与 `lib/libbrotlicommon.a` 的目录。

## 接管一个窗口

1. 单窗用 `Canvas.open`。共享时先开 `Atlas`，再用 `Canvas.openShared`，最后关闭图集。
   一份图集最多连接 8 个画布。每个画布仍有 4 个场景。应用负责图片解码和文字整形。
2. 提交场景后调用 `prepare` 或直接调用 `frame`。用 `status()` 只读查询。
   `Options.present` 是请求。以 `capabilities().present` 为准。Direct3D 构建与 Vulkan
   相同，报告 fifo 或 mailbox。macOS 报告系统合成。时间戳不可用时，GPU 耗时留空。
3. 向 `frame` 传入同一单调时钟的纳秒值。结合 `more`、`step_ns` 和窗口事件调度。
   仅当 `drawn` 成立时，空的 `rects` 才表示全绘。成功提交后才推进目标历史。
   `diagnostics()` 分别记录重绘面积、输出变化、复制、呈现与缓存命中。
4. 隐藏和重新显示时调用 `setVisible`。零尺寸和隐藏暂停提交。窗口销毁前调用
   `detach`，之后可 `attach` 到新窗口。`busy` 时保留变化，等宿主下一次机会再试。
   设备丢失后重建整个共享域，重交图片、字形页和外部资源。
5. `Scene.view()` 借用场景。修改或释放前结束使用。用 `Canvas.hit` 查询逻辑点。
   诊断代码可使用 `memory()`、`largest()` 和 `Atlas.progress()`。直接访问 Vulkan
   设备、队列和图层内部字段的调用方需要先移到公共接口。

## 资源交接

同键替换只发布最新修订。通过 `Atlas.pictureInfo` 查询。监听器里按
`event.scenes(canvas)` 的 4 位掩码标记需要重建的场景，返回后再重建。
回调中不要修改图集。传入的外部句柄必须来自当前进程可以访问的有效资源。

- 先检查 `bc7`、`dma_buf`、`dxgi_shared`、`iosurface` 和 `export_dma_buf`。
  能力不满足时由宿主提供预乘 RGBA8。DMA-BUF 导出仅用于可用的 Linux Vulkan 设备。
- Direct3D 11 借用共享句柄。生产者完成写入并交出键后，调用
  `importKeyed(key, desc, .{ .acquire = 19, .release = 23 })`。19 和 23 是示例值。
  生产者重新取得释放键后再写。无法获取时处理 `error.Busy`。
  只有 `-Dbackend=d3d11` 接受交接键，其他后端返回 `error.Unsupported`。
  `importExternal` 的输入没有交接键，必须只读。Direct3D 12 只接受 NT 句柄。
- CA 在调用期间借用已写完的单平面 IOSurface。支持预乘 BGRA8 和 RGBA8。
  显式 Metal 纹理返回 `error.MetalTextureUnsupported`。CA 不接收 BC7。
  穷举导入错误的代码需按目标处理差异。
- 首次 `tapped()` 启用读回。帧后取到 null 为止。最多保留 3 帧，首次和中断后取全图。
  在下一次调用画布之前使用完返回的切片。按矩形顺序读取紧密排列的 BGRA8 字节。

## Windows 的 Direct3D 层

Direct3D 11 和 Direct3D 12 只有一份实现，在 `src/gpu/direct/`。它用 Direct3D 回答 Vulkan 调用。
`desktop/` 用 `-Dbackend=d3d11` 和 `-Dbackend=d3d12` 使用这一层，渲染器与 `-Dbackend=vulkan` 相同。
`src/` 用根模块的 `zui_features.direct` 使用同一层。
两处使用同一组着色器，文件在 `src/shaders/`。

这两个构建不打开 `vulkan-1.dll`。编译时仍需要 Vulkan 头文件。
交换链使用顺序翻转，窗口缓冲在提交后保留内容。所以提交只复制变化区和缓冲的欠补区，
`capabilities().partial_copy` 为 true。这条路径还没有在 Windows 实机上运行过。

## 比较和回退

在完整仓库执行。交叉编译和模型测试不覆盖真实设备的合成、功耗及显示延迟。

```sh
zig build test test-desktop test-contract test-replay check-desktop
zig build check-package
zig build test-ca -Doptimize=ReleaseFast -Dmodel-frames=125
```

在 Windows 上另运行 `zig build test-native -Dbackend=d3d11` 和 `-Dbackend=d3d12`，在 macOS 上用
`-Dbackend=ca`。Linux Wayland 使用 `-Dbackend=vulkan`。
窗口场景与命令见仓库的 `Benchmark/native/README.md`。使用不同输出路径保存两组结果。

遇到残影时先停止对应路径的切换。以下设置可独立检查四项复用，并要求下帧全绘。
保留失败帧、输入、设备、驱动、特性配置和时间戳缺失信息。

```zig
canvas.setOptimizations(.{
    .partial_copy = false,
    .scroll = false,
    .glass = false,
    .retained_raster = false,
});
canvas.damageAll();
```

若要持续生成全绘参照，每一帧都要调用 `damageAll`。Vulkan 和 Direct3D
可以继续使用已分配的离屏纹理，每帧重新绘制所需图层。用 `diagnostics()`
确认参照帧的 `cache_hits` 和 `scroll_pixels` 均为零。

依次核对像素、资源回收、事件时延、吞吐、内存、空闲和长测。任一场景回退或缺少
必要的同机证据时，去掉 `-Dbackend` 选项，即回到 `src/`。

本次回归使用的旧源码提交为 `4f666315e51d7fc9084e352791dd5f5316f89d9d`。
该提交的本地归档用 Zig 0.17.1 计算的包哈希如下。公开发行包应以其原始锁定值为准。

```text
zui-0.1.4-lz4cWhZKCwCWOMyg_cKd-tI2_hxAl0CBTxIf0gWgjA7U
```

接口与限制见 [SPEC.md](SPEC.md)。变更范围见 [CHANGELOG.md](CHANGELOG.md)。
