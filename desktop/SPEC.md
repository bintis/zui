# zui — 接口

状态：P0，P3（保留式场景，组动效）。只有主管改本文件。施工线需要不同的接口时，在交接说明中写出。
文体：ASD-STE100 风格的中文。未做正式 ASD-STE100 检查。

## 1. 范围（P0）

- 支持 Linux Wayland、Windows、macOS、iOS 和 Android。
- 内容包括实例渲染、纹理、路径栅格化、离屏层、保留式场景、动效与命中测试。
- 窗口系统、输入、文本整形、应用控件与图片解码由调用方提供。

### 1.1 桌面目标和兼容期

同一二进制只编入一个绘制和提交实现。应用负责窗口、事件、文字整形和图片解码。
ZUI 持有场景、资源、合成与呈现状态。应用用同一套 `Surface`、`Size`、`Atlas`、
`Canvas` 和 `Scene` 调用。兼容基准是提交 `4f666315e51d7fc9084e352791dd5f5316f89d9d`。

| 目标 | 实现 | Surface.display | Surface.window |
| --- | --- | --- | --- |
| Linux 桌面 | Vulkan | wl_display | wl_surface |
| Windows | Vulkan，或经共用层运行的 Direct3D 11、Direct3D 12 | HINSTANCE | HWND |
| macOS | Core Animation | 宿主视图 | 父 CALayer |
| macOS Vulkan 对照和 iOS | MoltenVK | 宿主对象 | CAMetalLayer |
| Android | Vulkan | 宿主对象 | ANativeWindow |

- 构建选项为 `-Dbackend=auto|vulkan|d3d11|d3d12|ca`。auto 是默认值，只编译 `src/`，不编译本目录。
  iOS 和 Android 只使用现有路径。d3d11 和 d3d12 仅适用于 Windows。CA 仅适用于 macOS。
  选项与目标不相容时构建失败。
- d3d11 和 d3d12 运行与 vulkan 相同的渲染器。`src/gpu/direct/` 的层用 Direct3D 回答 Vulkan 调用。
  `src/` 用 `zui_features.direct` 使用同一层。仓库只有这一份 Direct3D 实现。
  d3d11 和 d3d12 不打开 `vulkan-1.dll`，编译时需要 Vulkan 头文件。CA 不需要 Vulkan 头和着色器。
- 每个窗口只有一个提交方。窗口及其连接、视图或父层由调用方保持到 detach 或 close。
  CA 的层操作在主线程上完成。库只修改自己添加的子树。Direct3D 层以窗口样式
  `WS_EX_NOREDIRECTIONBITMAP` 区分普通与预乘透明窗口。父层材质和窗口输入保留给应用。
  Windows 子窗口后方的底色由宿主绘制。预乘合成不会移除子窗口自己的 GDI 内容。
  Windows 构建在创建和尺寸重建时按实际客户区配置交换链。画布和读回保持调用方请求的尺寸。
  两者不同时从左上角复制完整交集，清空多余区域，暂停局部复制。
  最小化或客户区为空时重建返回忙，宿主应通知暂停。
- 原有调用与特性是最低要求。未通过本机功能、逐帧画面、内存和所有可配对性能指标的
  实现保持实验状态。缺显示、平台或必需指标时继续提供原路径。不能放宽门槛或跳过特性。
  运行时不可在同一窗口另启第二个后端。切换使用独立构建和旧版本包。

### 1.2 帧与所有权

- 一个线程。输入时间是调用方单调时钟的纳秒值。每次 frame 只采样一次动效。
  帧视图借用当次节点、实例、批次和资源代次。持久层只保存自有内容或受控的资源引用。
  每个实例 64 字节。帧执行不阻塞等待重试。宿主根据返回状态决定下次唤醒。
- `prepare` 尝试准备目标，`status` 只读。状态包含 ready、stale、busy、paused、
  detached 和 lost。隐藏、零宽或零高时保留变化并停止提交。重新显示、重绑和重建后
  首帧完整刷新。设备丢失使所有共享画布失效。宿主按原始来源重建共享资源和外部输入。
- `capabilities` 报告实际后端、呈现模式、透明、取帧、压缩、导入、管线缓存和 GPU 计时。
  无稳定的异步时间戳时，`gpuTime` 返回 0。CPU 提交时间与显示时间另记。
  `diagnostics` 给出阶段、上传、栅格化、复制、呈现区域和复用计数。
- `Frame.drawn` 只在输出成功交付时成立。此时空的 `rects` 表示整帧。
  `rects` 记录本次重画范围。输出变化还包含上次成功提交后积累的未交付部分。
  每个目标缓冲另记欠补区域。复制区域合并欠补区与本次变化。提示按后端规则计算。
  Direct3D 使用顺序翻转的交换链，窗口缓冲在提交后保留内容，所以 d3d11 和 d3d12 也做局部复制。
  Direct3D 11 的层自己计算图像序号，多报告一个图像，复制区域可能偏大，不会偏小。
  只有提交成功才能推进历史。失败时保留变化、撤销未发布的取帧，必要时整面刷新。
- `hit` 在逻辑坐标中按显示顺序逆序查询，遵守组变换、圆角与裁剪。返回场景、项目和组标识。
  `scroll` 只提供复用提示。比例、内容、依赖或裁剪不符时走普通重绘。背景复用必须验证
  输入顺序、区域、缩放和效果依赖。`setOptimizations` 分开控制局部补拷、滚动、背景和
  栅格内容复用。关闭 `retained_raster` 时，Vulkan 和 Direct3D 对本帧用到的离屏图层重新
  绘制，允许复用存储空间。CA 保留宿主子树，重新计算批次和效果分块。调用方要求全量
  参照时还要关闭其余复用并对每帧调用 `damageAll`。
- `Atlas` 最多供八个画布共享，生命周期长于全部关联画布。每个画布独立保存四个场景、
  目标历史和读回队列。`limits` 与 `setLimits` 管理预算。`pictureInfo` 给出尺寸、就绪和版本。
  连发替换只发布最新版本。`setPictureListener` 在可用和移除时同步通知，键只在回调中借用。
  在回调中使用 `event.scenes(canvas)` 查询引用该键的场景，最低位对应场景 0。只重建返回位
  指示的场景。仅预取、已移除和属于其他图集的场景不计入。回调不得重入修改该共享域。
  调用方移交的像素按原契约释放一次。
- 外部资源由生产者保证交付前完成写入。接口不提供安全同步的输入须拒绝。
  原生资源按各自的 GPU 完成或合成器释放信号回收。首次或中断后的取帧完整，
  按序返回预乘 BGRA8，最多保留三帧。Linux 的导出缓冲与同步文件独立于窗口交换链。
  非 Linux 目标不提供此导出能力。
- 有键控互斥量的 DXGI 源由 `Canvas.importKeyed(key, desc, keys)` 接收 `DxgiKeys` 的
  `acquire` 和 `release` 两个键。只有 d3d11 接受交接键，其他后端返回 `error.Unsupported`。
  Direct3D 11 的层对获取只尝试一次，复制到自有纹理，然后交出释放键。未获准时返回 Busy。
  调用方重新取得交接键后才可写入。指定交接键而源无法同步时拒绝导入。
  `importExternal` 不带交接键，只允许交付完成写入后不再修改的纹理。
  Direct3D 12 只接受 NT 句柄。
- CA 只接受调用期间有效且完成写入的 IOSurface。要求 BGRA8 或 RGBA8、单平面、尺寸和行距
  匹配。ZUI 在只读锁内复制，返回后释放借用。不能无等待加锁时返回 Busy。
  非空的 Metal 纹理参数在 CA 路径返回 MetalTextureUnsupported，原 Vulkan 导入约定不变。

下列有关 Vulkan 对象、命令和交换链的实现细节适用于 vulkan、d3d11 和 d3d12 构建。
CA 遵守上述共同语义，按系统的 API 管理资源。

## 2. 目录

| 路径 | 内容 |
|---|---|
| `build.zig`、`build.zig.zon` | 模块、依赖、目标和构建步骤，见第 6 节 |
| `desktop/root.zig` | 第 3 节的公开声明与类型导出 |
| `desktop/features.zig` | 编译期特性开关 `Features`（通过消费方根模块 `pub const zui_features` 裁剪未启用的着色器、管线与表面通道，默认全开） |
| `desktop/minimal_check.zig` | 检查最小特性集的按需嵌入和裁剪 |
| `desktop/gpu/` | Vulkan 设备与交换链（`device.zig`、`target.zig`、`window_system.zig`、`driver.zig`、`pipelines.zig`、`export.zig`、`import.zig`，许可证 MIT）。Vulkan 声明在构建时由 `desktop/gpu/vulkan.h` 翻译（`addTranslateC`，模块名 `vulkan`，头文件目录来自 `ZUI_VULKAN_INCLUDE`，即 nixpkgs `vulkan-headers`）。`import.zig` 封装三端 Vulkan 外部内存纹理导入（Linux `dma-buf`、Windows `VK_KHR_external_memory_win32` DXGI Shared `HANDLE`、macOS `VK_EXT_metal_objects` `IOSurface`/Metal）。不链接 Vulkan 加载器。加载器在运行时打开。`window_system.zig` 的 `Library` 是两个平台的同一接口（`open`、`lookup`、`close`）。Linux 上 `Library` 是 `std.DynLib`，打开 `libvulkan.so.1`。Windows 上 `Library` 用 `std.os.windows.ntdll` 已有的 `LdrLoadDll`、`LdrGetProcedureAddress`、`LdrUnloadDll` 声明打开 `vulkan-1.dll`。d3d11 和 d3d12 构建中，`Library` 是模块 `zui_direct` 的函数表，不打开 `vulkan-1.dll`。macOS 上 `Library` 是 `std.DynLib`。`openLoader` 先打开 `libvulkan.1.dylib`，失败时打开 `libMoltenVK.dylib`。macOS 实例启用 `VK_EXT_metal_surface`。实例列出 `VK_KHR_portability_enumeration` 时（经 Vulkan 加载器），zui 也启用它，并设置 `VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR`。直接打开 MoltenVK 时没有这个扩展，zui 不请求它。设备报告 `VK_KHR_portability_subset` 时，zui 启用它 |
| `desktop/backend.zig`、`desktop/backend_options.zig` | 构建期后端选择与目标检查 |
| `desktop/frame.zig`、`desktop/frame_view.zig` | 帧状态、能力、计数、借用视图和命中 |
| `desktop/damage.zig`、`desktop/presentation.zig` | 重绘范围、每张交换图像的欠补区域与提交结果 |
| `desktop/scroll.zig`、`desktop/backdrop.zig` | 滚动内容与背景采样的依赖验证 |
| `desktop/resources.zig`、`desktop/textures.zig` | 图片修订、上传队列、预算、字形页和纹理槽 |
| `desktop/atlas.zig`、`desktop/canvas.zig`、`desktop/sheets.zig` | Vulkan 画布、上传、图层与小图合批 |
| `desktop/backends/vulkan/` | Vulkan 提交状态、滚动与效果合成 |
| `desktop/backends/native.zig`、`shared.zig`、`readback.zig` | CA 的画布、图集和读回队列 |
| `src/gpu/direct/` | 与 `src/` 共用的 Direct3D 11 和 Direct3D 12 层，模块名 `zui_direct`，根文件 `table.zig` |
| `desktop/backends/ca/` | CALayer 子树、IOSurface 池、文字缓存、分块栅格化与效果 |
| `desktop/glass.zig` | 玻璃、渐进模糊、主题波浪、448 字节参数与 32 字节常量 |
| `desktop/replay.zig` | 无窗口的场景与变化区回放 |
| `Benchmark/native/`、`Benchmark/consumer/` | 仓库内的桌面宿主、比较器、模型与消费者 |
| `desktop/surface.zig` | 全分辨率（`>1024px`）纹理槽选项、双缓冲即时流式表面与跨平台外部纹理描述符（`SurfaceOptions`、`ExternalFormat`、`ExternalHandle`、`ExternalTexture`） |
| `desktop/scene.zig` | `Scene`：64 字节实例写入、表外效果数组、差异、组、动效、命中测试 |
| `desktop/motion.zig` | 曲线公式（cubic、spring、decay） |
| `desktop/path.zig` | 路径 → `FT_Outline` → 覆盖率位图（FreeType 的 `extern` 声明在本文件中，所以 zui 不需要 FreeType 头文件）。FreeType 库由调用方提供。Linux 目标链接系统的 `freetype`。Windows 和 macOS 目标链接 `ZUI_FREETYPE` 目录下的 `lib/libfreetype.a`、`lib/libbrotlidec.a`、`lib/libbrotlicommon.a`。zui 没有自己的路径栅格器 |
| `src/shaders/` | 与 `src/` 共用的 GLSL 450 和 SPIR-V。构建脚本把每个 `.spv` 文件加入桌面模块 |

## 3. 公开声明（`desktop/root.zig`）

以下列出主要类型与调用。字段默认值和完整声明以源码为准。

```zig
pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    pub fn overlap(a: Rect, b: Rect) Rect // 交集；没有交集时宽或高为 0
};
pub const Color = [4]f32;
pub const Tag = u32;
pub const Size = struct { width: u32, height: u32, scale: f32 };
pub const Surface = struct { display: *anyopaque, window: *anyopaque };
// Linux：display 是 wl_display，window 是 wl_surface。
// Windows：display 是 HINSTANCE，window 是 HWND。
// macOS 和 iOS：display 不使用（任一非空指针），window 是 CAMetalLayer。
// Android：display 不使用（任一非空指针），window 是 ANativeWindow。

pub const Stop = struct { color: Color, position: f32 };
pub const Gradient = union(enum) {
    linear: struct { angle_degrees: f32, stops: []const Stop },
    radial: struct { center: [2]f32, radius: [2]f32, stops: []const Stop },
};
pub const Fill = union(enum) { color: Color, gradient: Gradient };
pub const Edge = struct { color: Color, width: f32 };
pub const Shadow = struct { color: Color, offset: [2]f32, blur: f32, spread: f32 };
pub const Fit = enum(u8) { fill, cover, contain };

pub const Command = union(enum) {
    move: [2]f32,
    line: [2]f32,
    cubic: [3][2]f32,
    arc: struct { center: [2]f32, radius: f32, from: f32, to: f32, clockwise: bool },
    close,
};
pub const Rule = enum(u8) { nonzero, even_odd };
pub const Join = enum(u8) { miter, round, bevel };
pub const Cap = enum(u8) { butt, round, square };
pub const Stroke = struct { width: f32, color: Color, join: Join = .miter, cap: Cap = .butt };
pub const Path = struct {
    id: u64 = 0,
    commands: []const Command,
    rule: Rule = .nonzero,
    fill: ?Fill = null,
    stroke: ?Stroke = null,
};
pub const Quad = struct { dest: Rect, source: Rect };
pub const Ease = struct { duration_ms: f32, curve: Curve };

pub const Item = union(enum) {
    box: struct { rect: Rect, radii: [4]f32 = @splat(0), fill: Fill, edge: ?Edge = null, ease: ?Ease = null },
    shadow: struct { rect: Rect, radii: [4]f32 = @splat(0), shadow: Shadow, ease: ?Ease = null },
    picture: struct { key: []const u8, rect: Rect, fit: Fit = .fill, radii: [4]f32 = @splat(0), alpha: f32 = 1, flip_y: bool = false, fade: [4]f32 = @splat(0) },
    glyphs: struct { page: u32, quads: []const Quad, color: Color },
    path: Path,
};
pub const Clip = struct { rect: Rect, radius: f32 = 0 };
pub const Group = struct {
    transform: [6]f32 = .{ 1, 0, 0, 1, 0, 0 },
    clip: ?Clip = null,
    alpha: f32 = 1,
    tone: [2]f32 = .{ 1, 1 },
    fade: ?[4]f32 = null,
    exit: ?Motion = null,
    blur: f32 = 0,
    backdrop_blur: f32 = 0,
    glass: ?*const Glass = null,
    progressive_blur: ?*const ProgressiveBlur = null,
    theme_wave: ?*const ThemeWave = null,
};

pub const Features = struct {
    glass: bool = true,
    progressive_blur: bool = true,
    theme_wave: bool = true,
    full_res_surface: bool = true,
    external_import: bool = true,
}; // 消费方根模块可定义 `pub const zui_features: zui.Features = .{ ... };` 在编译期裁剪能力

pub const Property = enum(u8) { translation, scale, opacity, tone };
pub const Curve = union(enum) {
    cubic: [4]f32,
    spring: struct { stiffness: f32, damping: f32, mass: f32 },
    decay: struct { time_constant_ms: f32 },
};
pub const Motion = struct {
    property: Property,
    to: [2]f32,
    duration_ms: f32,
    delay_ms: f32 = 0,
    curve: Curve,
    from: ?[2]f32 = null,
    repeat: u16 = 1,
    alternate: bool = false,
};

pub const Format = enum(u8) { rgba8, bc7 };
pub const Pixels = struct { format: Format, width: u32, height: u32, levels: u8 = 1, bytes: []const u8 };
pub const glyph_side: u32 = 1024;
pub const Box = extern struct { x: i32, y: i32, w: u32, h: u32 };
pub const Frame = struct {
    drawn: bool,
    more: bool,
    instances: u32,
    draws: u32,
    rects: []const Box = &.{},
    clear: bool = false,
    step_ns: u64 = std.math.maxInt(u64),
};
pub const Tap = struct { ns: u64, rects: []const Box, pixels: []const u8 };
pub const Error = error{Unavailable} || std.mem.Allocator.Error;

pub const Backend = enum { vulkan, d3d11, d3d12, ca };
pub const Present = enum(u8) { fifo, mailbox };
pub const Options = struct { present: Present = .fifo, images: u32 = 0, spare: bool = false };
pub const State = enum { ready, stale, busy, paused, detached, lost };
pub const Presentation = enum {
    unavailable, fifo, mailbox, core_animation, dma_buf,
};
pub const Hit = struct { scene: u8, tag: Tag, group: Tag };
pub const Scroll = struct {
    scene: u8,
    tag: Tag,
    viewport: Rect,
    offset_y: f32,
    version: u64,
    edits: []const Rect = &.{},
};
pub const Optimizations = struct {
    partial_copy: bool = true,
    retained_raster: bool = true,
    scroll: bool = true,
    glass: bool = true,
};

pub const Scene = struct {
    diff: bool = true,
    pub fn begin(s: *Scene) void
    pub fn item(s: *Scene, tag: Tag, value: Item) void
    pub fn push(s: *Scene, tag: Tag, group: Group) void
    pub fn pop(s: *Scene) void
    pub fn end(s: *Scene) void
    pub fn view(s: *const Scene) FrameView
    pub fn hit(s: *const Scene, point: [2]f32) ?Hit
    pub fn animate(s: *Scene, tag: Tag, motion: Motion, now_ns: u64) Allocator.Error!void
};

pub const Atlas = struct {
    pub fn open(gpa: Allocator, display: *anyopaque) Error!*Atlas
    pub fn close(a: *Atlas) void
    pub fn setLimits(a: *Atlas, budgets: ?[2]u64) void
    pub fn limits(a: *const Atlas) ?[2]u64
    pub fn progress(a: *const Atlas) Progress
    pub fn pictureInfo(a: *const Atlas, key: []const u8) ?PictureInfo
    pub fn setPictureListener(a: *Atlas, observer: ?PictureListener) void
};

pub const Canvas = struct {
    pub fn open(gpa: Allocator, surface: Surface, size: Size) Error!*Canvas
    pub fn openShared(
        gpa: Allocator, atlas: *Atlas, surface: Surface, size: Size, options: Options,
    ) Error!*Canvas
    pub fn close(c: *Canvas) void
    pub fn setVisible(c: *Canvas, visible: bool) void
    pub fn prepare(c: *Canvas) Status
    pub fn status(c: *const Canvas) Status
    pub fn capabilities(c: *const Canvas) Capabilities
    pub fn diagnostics(c: *const Canvas) Diagnostics
    pub fn hit(c: *const Canvas, point: [2]f32) ?Hit
    pub fn scroll(c: *Canvas, input: Scroll) void
    pub fn setOptimizations(c: *Canvas, options: Optimizations) void
    pub fn damageAll(c: *Canvas) void
    pub fn memory(c: *const Canvas) Memory
    pub fn trim(c: *Canvas) Allocator.Error!void
    pub fn resize(c: *Canvas, size: Size) void
    pub fn attach(c: *Canvas, surface: Surface) Error!void
    pub fn detach(c: *Canvas) void
    pub fn scene(c: *Canvas, index: u8) *Scene
    pub fn damage(c: *Canvas, rect: Rect) void
    pub fn frame(c: *Canvas, now_ns: u64, background: Color) Frame
    pub fn picture(c: *Canvas, key: []const u8, pixels: Pixels) Allocator.Error!void
    pub fn pictureFullRes(c: *Canvas, key: []const u8, pixels: Pixels, opts: SurfaceOptions) Allocator.Error!void
    pub fn updateStream(c: *Canvas, key: []const u8, pixels: Pixels) Allocator.Error!void
    pub fn importExternal(c: *Canvas, key: []const u8, desc: ExternalTexture) !void
    pub fn importKeyed(c: *Canvas, key: []const u8, desc: ExternalTexture, keys: DxgiKeys) !void
    pub fn dropPicture(c: *Canvas, key: []const u8) void
    pub fn pictureSize(c: *const Canvas, key: []const u8) ?[2]u32
    pub fn pictureUse(c: *Canvas, key: []const u8) ?[2]u32
    pub fn pictureRead(c: *Canvas, key: []const u8, size: [2]u32, levels: u8, file: anytype) !bool
    pub fn pictureTrim(c: *Canvas, limit_bytes: u64) void
    pub fn rest(c: *Canvas) bool
    pub fn largest(c: *const Canvas) [5]Layer
    pub fn glyphPage(c: *Canvas, colored: bool) ?u32
    pub fn glyphUpdate(c: *Canvas, page: u32, x: u32, y: u32, width: u32, height: u32, pixels: []const u8, row: u32) void
    pub fn glyphDrop(c: *Canvas, page: u32) void
    pub fn warmGlass(c: *Canvas, see_through: bool) Error!void
    pub fn gpuTime(c: *Canvas) u64
    pub fn tapped(c: *Canvas) Error!?Tap
};

pub const HostHeap = struct {
    bytes: std.atomic.Value(usize),
    pub const countable: bool
    pub var vulkan: HostHeap
    pub var count_vulkan: bool
    pub fn held(h: *HostHeap, block: ?*anyopaque, before: usize) ?*anyopaque
    pub fn free(h: *HostHeap, block: ?*anyopaque) void
};
```

## 4. 接口事实

### 4.1 桌面公共调用

- `zui.renderer` 给出编译选定的 `Backend`。用 `capabilities()` 查询已打开目标的属性。
  `Status.display` 表示场景或目标有待画变化。还要分别检查 `upload` 和 `unread`。
  `generation` 是目标代次，`device_generation` 是设备代次，`submitted` 只计接受的提交。
- `Options.present` 表示请求。`Capabilities.present` 是实际提交方式，类型为 `Presentation`。
  Vulkan 和 Direct3D 窗口返回 fifo 或 mailbox，导出画布返回 dma_buf。
  CA 提交由系统合成，返回 core_animation。目标尚未准备好、解绑或丢失时返回 unavailable。
  这个字段不表示画面实际上屏的时间。
- `Scene.view()` 借用当前及上一版的数组。调用方不得跨场景修改、下一帧或释放期保留切片。
  `Replay.open` 和 `close` 管理无窗口回放。在下一轮重建前调用 `next` 清除本轮变化记录。
- `Canvas.scroll` 在场景重建后调用。`viewport`、`offset_y` 和 `edits` 使用逻辑像素。
  给出非零组标签。以 `version` 标识内容代次。版本相同也要核对实际变换、实例和裁剪。
  切换复用开关本身不要求新帧。要立即比较全量结果时，关闭对应开关并调用 `damageAll`。
- `pictureInfo` 由图集提供，包含尺寸、可用性、修订和排队字节。
  `progress` 包含待处理数量、待上传字节、已上传字节和延后数量。
  `PictureListener` 接收上下文和 `PictureEvent`。取消监听时传入 null。
- `diagnostics().presented` 表示提交成功。矩形合并、整面补拷与系统合成会影响像素数。
  `Diagnostics` 中的绘制、变化、复制与呈现面积分别计算。需要单列回退原因与未取得的时间。
  计数按最近一次 `frame` 调用返回。Vulkan 的 `staged_bytes` 按提交的命令记录中每次成功暂存申请的长度
  累加，包括借用和扩容前的空间，排除对齐空隙。同一输入重试时，宿主逐次累计工作量。
- Direct3D 层在透明窗口使用 DirectComposition。CA 在父层下更新保留子树，
  需要时在 IOSurface 上按块栅格化。普通整块位移可以复用已栅格化的文字。
  分数缩放、颜色、字形页修订和实际生效的裁剪会参与复用判断。
  CA 不提供 BC7、DMA-BUF 导出和 GPU 时间戳。
- 无窗口宿主使用 `test-contract` 和 `test-replay`。窗口用例与回退步骤见 [迁移说明](MIGRATION.md)。

### 4.2 通用约定及 Vulkan 路径

- 长度是逻辑像素，原点在左上角。`Size` 是设备像素和缩放比例。zui 乘以 `scale`。
- `Color` 是非预乘 RGBA，0 到 1。
- 参数中的切片只在调用期间有效。zui 复制它需要保留的内容。
- 帧路径上的函数不返回错误。失败的项目不画；分配失败时丢弃这一帧，保留上一帧。
- 没有函数阻塞。`vkAcquireNextImageKHR` 用超时 0。

`Canvas`：

- 在 Vulkan 构建中，`open` 打开设备和 swap chain。每个进程一个设备。`Unavailable`：没有 Vulkan 或 surface 不能用。
- `detach` 解除目标，保留设备、图片和场景。窗口消失时调用。之后 `frame` 返回 `drawn = false`。
- `attach` 绑定新目标。恢复后的第一帧整面重画。目标不可用时返回 `Unavailable`。
- surface 支持 identity 变换时，swap chain 用 identity；不支持时用 surface 的当前变换。Android 上 `VK_SUBOPTIMAL_KHR` 不重建 swap chain。

`HostHeap`：

- `HostHeap` 计数 C 堆的块。`bytes` 是每个块的 `malloc_usable_size` 之和。`held` 加上新块的可用字节数，减去 `before`，然后返回这个块；块为 null 时不改变计数。`free` 减去块的可用字节数，然后释放这个块。计数用原子操作，驱动的线程也可以调用。
- `countable` 为 false 时（C 库没有 `malloc_usable_size`），zui 不安装回调。
- `count_vulkan` 在设备打开时读取。它为 true 且 `countable` 为 true 时，zui 把 Vulkan 主机分配回调传给 `vkCreateInstance`、`vkCreateDevice`、`vkDestroyDevice` 和 `vkDestroyInstance`，`vulkan.bytes` 是 Vulkan loader 和驱动的主机堆字节数。它为 false 时，zui 传 null，没有回调，也没有计数。设备关闭前，修改 `count_vulkan` 不改变已打开的设备。

`Canvas` 的帧和资源

- `scene(index)`：固定 4 个场景，0 在最后面，3 在最前面。
- `damage`：调用方的变化矩形。`frame` 把它们与场景差异和动效包围盒合并。`damage` 立即用当前的 `scale` 换算成设备像素。重叠的矩形在合并增加很少面积时合并，否则尽量切掉重叠部分。超过 16 个矩形时，合并增加面积最少的两个矩形。
- `frame`：设计第 6 节的流程。先用 `background` 填充 damage 区域，再画 4 个场景。surface 没有准备好时返回 `drawn = false`，damage 保留到下一帧。swap chain 的大小用 surface 报告的当前大小（Win32 上是窗口客户区）。surface 不报告当前大小时，zui 用 `resize` 的大小，并限制在 surface 允许的范围内。当前大小为 0（例如窗口最小化）时，surface 没有准备好。有活动动效、排队上传、未提交的变化或未读抽取时，结合 `more` 和 `status` 调度。暂停和脱离期间由窗口事件唤醒。`instances` 和 `draws` 是这一帧画的实例数和绘制调用数。`rects` 是这一帧画过的合并后 damage 区域（设备像素，含调用方的 damage 和 canvas 自己的 damage，例如图片上传完成）。`rects` 有效到下一次 `damage` 或 `frame` 调用。整个 surface 重画、窗口重新显示后的第一帧，或这一帧没有画时，`rects` 是空切片。`clear` 为 true 时，surface 支持预乘合成 alpha，`background` 的 alpha 原样写入，没有画的区域透明。surface 不支持时，zui 按 alpha 1 画 `background`，`clear` 为 false。
- `picture`：把像素复制到 staging，按每帧上限（2 MiB）分帧上传。同一 key 替换旧图片。内存不足时返回 `error.OutOfMemory`，不保留这张图片。没有空位时不保留图片，也不报错。`rgba8` 且 `levels = 1` 时，zui 在 GPU 上用 `vkCmdBlitImage` 生成 mip。`bc7` 的 mip 由调用方给出。长边超过 1024 的图片放进 1024 类：有多级 mip 时，zui 去掉开头的级别，直到长边不超过 1024；`rgba8` 只有一级时，zui 在 CPU 上把它每次缩小一半，直到长边不超过 1024。每次缩小时，新宽 = max(1, ⌈宽 / 2⌉)，新高 = max(1, ⌈高 / 2⌉)。输出像素 (x, y) 取源列 2x、min(2x + 1, 宽 − 1) 与源行 2y、min(2y + 1, 高 − 1) 的 4 个像素，每个通道取 (和 + 2) / 4 的整数商。奇数宽或高的最后一列或一行因此进入最后一个输出像素，源像素不丢失。`bc7` 的每一级都是整层的方形块数据，边长是图片所在尺寸类的边长，图片在左上角；`bc7` 不计入 2 MiB 上限；长边超过 1024 时，不保留图片。`pictureSize` 和 `pictureUse` 返回存入后的宽和高。
- `rgba8` 像素是预乘 alpha 的 RGBA8，与彩色 glyph 页相同。
- `pictureRead`：为一张 `bc7` 图片取一个位置，由 `file.fill` 直接写入 staging 的映射内存，并在同一帧录制复制。设备没有 BC7 或没有空位时返回 false；`fill` 返回 false 时返回 `error.Unavailable`。两种情况都不保留图片。
- `pictureSize`：图片已经存入（`picture` 之后、没有被删除）时返回宽和高，不看是否已经上传；没有这个 key 时返回 null。没有副作用。
- `pictureUse`：调用方要画这个图片时调用。图片还没有上传、并且这一帧的上传上限（2 MiB，第一次上传总是允许）还够时，zui 立即记录这次上传（块的图像还不存在时先创建它）（在同一个命令缓冲区中先于绘制），图片在这一帧就可以画。图片可以绘制时返回宽和高；否则返回 null。上限只计字节，不计时间。所以 CPU 负载不改变一帧上传的图片集合。字节从这一帧的第一次 `Scene.begin`、`pictureUse` 或 `frame` 开始计算。
- `pictureFullRes` / `updateStream` / `importExternal` / `dropPicture`：绕过 1024px 降采样桶与 2 MiB 分帧限流，直接分配独立全分辨率 2D 纹理槽（支持双缓冲即时更新的 OSR 流式帧）或导入外部 GPU 共享内存纹理（Linux `dma-buf`、Windows DXGI Shared `HANDLE`、macOS `IOSurface`/Metal）。使用非正方形 UV 归一化，由 `dropPicture` 显式回收。
- `backdrop_blur` / `glass` / `progressive_blur` / `theme_wave`：背景效果组在绘制组内项目之前拷贝裁剪区外扩像素并合成回目标；`glass` / `progressive_blur` / `theme_wave` 数据存放在 `Scene` 表外 `effects` 数组，不增加 `Instance`（保持 `@sizeOf(Instance) == 64`）与常规 `zui.vert`/`zui.frag` 主路径分支；当消费方通过 `root.zui_features` 关闭这些特性时，`glass.frag.spv` 与对应管线在编译期完全剔除。
- `glass` 的来源（`source`）：`.none` 不读背景，也不加 pass；damage 只包含改变的部分。`.frost` 读缩小的模糊存储，`blur` 是高斯偏差（逻辑像素）。`.sharp` 读镜片副本。`.blur` 读原尺寸的副本，`blur` 的一半是高斯偏差。`edge = .clamp` 的玻璃只读自己的矩形，外扩是 0。`edge = .open` 的 `.sharp` 外扩 16 逻辑像素，其他来源外扩 max(`blur`, `bezel` × `refraction` × 0.5)。读背景的玻璃在 damage 碰到它的外扩范围时整个重画。
- `glass` 的记录：`GpuParams` 是 448 字节。`meta` 在偏移 112，`optics_d` 在 128，`optics_e` 在 144，`glow` 在 160，`press` 在 176，`pane_rects` 在 192，`pane_radii` 在 320。`optics_e[3]` 是镜片副本缩小的 mip 级数。参数缓冲区为两个帧槽各保留一段，所以 CPU 不改写 GPU 正在读的记录。
- `glass` 的存储：`.frost` 用线性 `vkCmdBlitImage` 把玻璃矩形缩小到 1/4，然后做水平和垂直两次模糊。玻璃超过 400,000 设备像素并且偏差不小于 16 设备像素时，缩小到 1/8。每个 `.frost` 或 `.blur` 玻璃有自己的存储（两个图像）。所有 `.sharp` 玻璃共用一个镜片副本：最大 512 × 256，3 级 mip；更大的镜片先缩小一半，直到放得下。
- `glass` 的上限：全部玻璃存储和参数缓冲区一起最多 4,194,304 字节。计划按 128 × 128 纹素的块计算，并使用驱动报告的实际字节数。超过上限时，存储最大的玻璃在这一帧按 `.none` 画：填充色保留它的 `tint` 和色调范围，没有模糊和折射。
- `glass` 的释放：`pictureTrim` 在 GPU 空闲时释放最近一次重建没有使用的存储，不等待 GPU。场景没有效果组时，它也释放参数缓冲区。存储计入 `Memory.layers`，参数缓冲区计入 `Memory.records`。没有玻璃组时，没有存储、参数缓冲区和附加 pass。
- `glass` 的 `keep_alpha`：结果 alpha = 背景 alpha + (1 − 背景 alpha) × `tint` 的 alpha，再按形状的覆盖率混合。一次预乘混合不能同时替换颜色和保留 alpha。所以 zui 画两次：第一次只写入遮盖量，第二次用只写 RGB 的管线写入颜色。
- `warmGlass`：在第一次使用前创建模糊管线和玻璃管线。`see_through` 为 true 时，也创建 `keep_alpha` 的管线。调用方在换到玻璃外观时调用它，管线就不在打开页面的帧中创建。
- `rest`：调用方在画面静止时调用，不在帧内调用。组的图层图像的像素数超过所需的 2 倍时，zui 新建一个较小的图像，并把有效像素复制过去。新图像的每条边是所需长度加 1/8，并且不超过旧图像。每次调用最多新建 2 MiB 的图像；第一个图层总是允许。zui 不等待 GPU，不呈现画面，不增加损坏区域。返回 true 时，调用方稍后再调用一次；旧图像在 GPU 用完后的那次调用中释放。导出的画布不做这一步。
- 组的图层：没有项目并且没有背景效果子组的组不创建图层，也不加 pass。一帧新建的图层图像共用一个显存块；超过 256 KiB 的图像有自己的显存块。zui 先使用已有块中的空闲部分，然后才创建新块。块中没有图像时，zui 释放这个块。块中的空闲字节计入 `Memory.layers`。模糊组的图像不超过 256 KiB，并且组内没有图层和背景效果时，组使用图层页的一个格子。图层页有两个图像：一列格子的清晰图像，和每个格子一层的模糊图像。zui 用一个 pass 画一页中所有改变的格子，然后每个格子用一个水平模糊 pass。图层不再使用格子时，图层页保留；图层页总数将超过 8 MiB 时，zui 先释放这一帧没有使用的格子和空的图层页。`rest` 也创建图层用的过滤管线，管线就不在打开页面的帧中创建。
- `largest`：返回占用显存最多的 5 个图层，从大到小。不足 5 个时，其余项为空。只供跟踪输出使用。
- `pictureTrim`：按整个图片块（包括备用块）计算显存字节数。总数超过上限时，zui 整块删除没有被当前重建使用的块（块中的图片一起删除）。`picture` 存入的图片算作最近一次开始的重建使用的图片，直到这个场景的下一次重建。所以 zui 不删除上一次重建以后存入图片的块，调用方不需要再次存入这张图片。顺序：先删除没有保留图片的块，再删除有保留图片的块，最后删除备用块。同一组中，最近一次使用最早的块先删除。
- 图片上限（`atlas.textures.limits`）：默认是 null，没有上限。值是两个字节数：128 类的块，和更大的类的块。设置上限后，更大的类的图片一律存为不带 mip 的图片：只存第 0 级，放进同一尺寸的不带 mip 的类。这个类的块的图像只有 1 级，所以取样不读取不存在的级。不带 mip 的块：第一块 1 层，每个新块的层数是这个类最大块的 2 倍，最多是类深度的 1/4（256 类 16 层，512 类 4 层，1024 类 2 层）。新图片需要新块并且超过上限时，zui 先取走一张旧图片的层：先取没有保留的图片，再取保留的图片；同一组中先取最早使用的。这张旧图片属于另一类时，zui 整块删除最久没有使用的块。当前重建、上一次重建和正在执行 `exit` 的组所用的层不取走。绘制期间读取的压缩图片先使用已经离开画面的图片的层；新块在画面静止时创建。图片没有可取的层时，zui 仍然创建新块，总数暂时超过上限；`pictureTrim` 以后删除多出的块。所有 64 个块位置都已使用并且类中没有空层时，`picture` 不保留图片。例：上限是 {24 MiB, 4 MiB} 时，屏幕上的 80 张 256 像素图片都不带 mip，图片块共 24,903,680 字节。
- 保留（`atlas.textures.keep(key, home)`）：`home` 是调用方给页面的编号，0 表示不保留。zui 记住最近使用的 16 个 `home`。一个 `home` 最后一次显示的图片是保留的图片。
- 上传顺序：当前重建显示的图片、当前重建用 `pictureUse` 请求的图片和上一次重建以后存入的图片，先上传。设置上限后，其他图片在有 damage 的帧中不上传：保留的图片等待没有 damage 的帧；没有保留的图片从队列和 `Textures` 中删除，`pictureSize` 返回 null，调用方需要时再次存入。同一 key 再次存入时，图片继承原来的显示状态和 `home`。每帧上限不变。没有上限时，所有图片按显示顺序上传，不删除。
- `dropPicture` 立即释放层，不看层是否正在使用。
- `glyphPage`：一个 `glyph_side` × `glyph_side` 的页。`colored = false` 是 R8 覆盖率，`true` 是预乘 RGBA8。没有空间时返回 null。
- `glyphUpdate`：写入页中的一个区域。`row` 是 `pixels` 的行字节数。
- `gpuTime`：上次调用以后完成的帧的 GPU 纳秒数，读取后清零。
- `tapped`：帧抽取，用于测试工具。第一次调用打开抽取，抽取一直开到 `close`。打开后，每个提交显示的帧在同一个命令缓冲区中把它的 damage 矩形从画面图像复制到一个主机可见、持久映射的缓冲区。打开后的第一帧、`resize` 后的第一帧和抽取丢失后的第一帧是整个画面（一个矩形）。zui 保存最近 3 个没有读取的抽取帧。`tapped` 返回最早的、GPU 已经完成的、还没有返回过的抽取帧；没有这样的帧时返回 null。`tapped` 不等待：它用超时 0 检查这一帧的 fence。设备错误时返回 `error.Unavailable`。`ns` 是 `vkQueuePresentKHR` 返回后读取的 `std.Io.Clock.awake` 时间（Linux 上是 `CLOCK_MONOTONIC`）。`rects` 是设备像素的矩形，按顺序。`pixels` 是这些矩形的像素：矩形一个接一个，每个矩形从上到下逐行，每行从左到右，没有行填充；每个像素 4 个字节，顺序 B、G、R、A（`VK_FORMAT_B8G8R8A8_UNORM`），颜色是画面图像中的预乘 alpha 值。`rects` 和 `pixels` 有效到下一次调用 `Canvas` 的任何函数。调用方在每次 `frame` 后循环调用 `tapped` 直到 null，就不会丢失帧。3 个帧都没有读取时，下一帧覆盖最早的一帧，并且是整个画面。没有调用过 `tapped` 时，zui 不复制，不分配缓冲区。

`Scene`：

- `begin` 到 `end` 重建整个场景。`diff = true` 时，`end` 与上一次重建比较（按顺序、tag 和内容哈希），只为差异添加 damage。前面的项目数改变时，后面相同的项目不进入 damage。已经在 canvas damage 中的差异不再添加，所以调用方在 `end` 前调用 `Canvas.damage`。差异超过 8 个矩形（调用方已经给出 damage 时超过 24 个）时，`end` 合并增加面积最少的两个矩形。
- `diff = false`：`end` 不比较，也不添加 damage。场景自己也不添加 damage（动效、图片上传完成都不添加）。调用方用 `Canvas.damage` 给出全部变化，场景只需要包含与 damage 相交的项目。damage 以外的画面保持上一帧的内容。
- 图片项目的图片还没有上传完时，不画任何东西，但这个图片按“最近显示”排在上传队列前面。上传完成后 `pictureUse` 不再是 null，调用方重画这个项目。
- `push` 和 `pop` 成对。组嵌套：变换相乘，裁剪相交，`alpha` 和 `tone` 相乘。`fade` 不为 null 时，组画到离屏层，再按 `fade`（上、右、下、左的渐隐长度）合成。离屏层的范围是组的 `clip` 矩形；没有 `clip` 时是整个画面。
- `blur` 大于 0 的组画到离屏层（与 `fade` 相同），模糊后再合成。`blur` 是逻辑像素，sigma 是 `blur` 的一半。`fade` 和 `blur` 可以一起用。层的模糊结果按组的 key（组和子树的内容、设备框的尺寸（位置的竖直小数部分不进入 key）、`blur`、实例字节）缓存；key 不变时不重画模糊。模糊组的每条边不超过 1024 设备像素，并且外层只有其他变换中的直角裁剪时，层包含整个组，key 不含外层裁剪，合成时才应用外层裁剪。所以滚动不重画被视口切断的组。组自己的层和 `.frost` 存储的每个模糊 pass 在写入 8 位图像前，给每个颜色通道加上由像素位置决定的噪声，幅度小于半级。所以平缓的颜色渐变没有彩色条纹，单色区域不变。图层页的格子不加噪声，因为格子的位置可以改变。
- `backdrop_blur` 大于 0 的组在绘制组内项目之前，拷贝当前渲染目标在裁剪矩形外扩 `backdrop_blur` 范围内的像素，按 `backdrop_blur` 逻辑像素模糊后按组裁剪（含圆角）、`alpha` 和 `tone` 合成回目标，再绘制组内项目。damage 碰到这个外扩范围时，整个外扩范围进入 damage。
- `tone` 是 `[饱和度, 亮度]`，`{ 1, 1 }` 不改变颜色。组的 `tone` 乘到它的所有子项上。
- `item` 的 `picture`：key 没有准备好时不画。`fade` 是画出的矩形的上、右、下、左的渐隐长度，单位和曲线与组的 `fade` 相同（屏幕上的逻辑像素，不随变换缩放）。片段着色器把渐隐乘到图片自己的绘制中，不用离屏层。在缩小的模糊层中，着色器取中心的 4 个设备像素的平均值，这与离屏层的线性取样相同。damage 是图片自己的矩形。矩形的边与屏幕的边平行时，结果与只有这张图片、`clip` 是同一矩形的 `fade` 组相差不超过 1/255。`glyphs` 的 `source` 是页中的像素坐标。
- `path`：按当前变换后的设备像素尺寸栅格化，结果按内容哈希加尺寸缓存。`id` 不为 0 时，缓存键是 `id` 加尺寸和描边参数，不哈希路径命令；调用方保证同一个 `id` 的命令和填充规则相同。路径已打开时，`arc` 先画一条直线到圆弧起点（与 NanoVG 相同）。zui 把 `cubic` 原样交给 FreeType，把 `arc` 拆成每段不超过 90° 的三次曲线；填充和描边都不先折成直线。
- `animate`：只支持组的 tag。动效在 `now_ns` 开始。`now_ns` 与 `frame` 的 `now_ns` 用同一个时钟。`from` 为 null 时，动效从组在 `now_ns` 时的当前值和速度开始。`from` 不为 null 时，动效从 `from` 开始，速度保持当前速度。同一属性的新动效替换旧动效。内存不足时返回 `error.OutOfMemory`，组保持原来的动效；调用方保留这个动效，下一帧再给一次。同一个 tag 的所有组一起动。tag 在下一次重建中仍然存在时，动效保留。动效停在静止值（平移 0，缩放 1，不透明度 1，tone `{ 1, 1 }`）时，zui 删除它。动效停在其他值时，zui 保留它，直到 tag 消失。
- `ease`：`box` 或 `shadow` 有 `ease` 且 tag 不为 0 时，如果上一次重建有同一个 tag 的带 `ease` 的项目，zui 在 `ease` 时间内把显示值从旧值变到新的矩形、圆角、填充颜色、边框颜色、边框宽度和阴影模糊。渐变填充和项目种类改变不过渡。过渡中给出新值时，从当前显示值开始。过渡进行时 `Frame.more` 为 true。
- `exit`：有 `exit` 的组的 tag 不在新的重建中时，`end` 把它最后的实例（组和子项）保留在场景末尾，并开始 `exit`。这个组的所有动效结束后，zui 删除这些实例，并为它们的包围盒添加 damage。设置图片上限后，这些实例的图片层在此期间不给其他图片。tag 在后来的重建中回来时，保留的副本删除，组从当前显示值动到它的静止值。
- `repeat` 和 `alternate`：`repeat` 是动效的次数，0 表示一直重复。`alternate` 为 true 时，奇数次从 `to` 回到 `from`。有限次重复结束后，值是 `to`；`alternate` 为 true 并且 `repeat` 是偶数时，值是 `from`。重复的动效在停止前一直让 `Frame.more` 为 true。重复的 cubic 动效把 `Frame.step_ns` 设为显示值移动 1 个设备像素（opacity 和 tone 为 1/255）所用的最短时间；调用方可以在这个时间后再请求一帧，而不是在每个显示周期请求。其他曲线给出 0，表示下一个显示周期。可见区域为空的动效和没有重复动效时 `step_ns` 是 `maxInt(u64)`。有限次的 cubic 或 decay 动效在一帧没有画出变化时不让 `Frame.more` 为 true，`step_ns` 最多是到它结束的时间；spring 动效和还没有开始的动效让 `Frame.more` 为 true。
- `Property.tone`：动效改变组的 `tone`。静止值是 `{ 1, 1 }`。
- 内存：CPU 上每个实例只保留包围盒、tag、组编号，以及差异比较用的哈希。

## 5. 绘制数据

按设计第 4 节，有以下不同：

- 种类只有 `box`、`shadow`、`mask`、`picture`。字形和路径都是 `mask`。`picture` 的 `fade` 是 4 个 f16，放在 `fill`（上、右）和 `edge_color`（下、左）中，标志位是 4；实例仍然是 64 字节。
- 纹理放在固定大小的数组块中，每块属于一个类：glyph R8、彩色 glyph RGBA8、路径 R8（每块 4 层），`rgba8` 和 `bc7` 图片各有 128、256、512、1024 四个尺寸类（每块 64、64、16、8 层，带 mip），以及按需分配的独立全分辨率表面槽（`surface_class`）与外部内存导入槽（`external_class`）。一个类的所有块都满时，在空闲的描述符位置创建一个新块；旧块不复制、不改变。块中最后一层释放时（例如 `pictureTrim` 或 `dropPicture` 删除图片），块被释放。最多 64 个块。P0 的调用方只发 `rgba8`。路径默认最多用 2 个块；当空闲描述符槽位大于 8 时自动扩容至最多 16 个块，满足高频矢量路径场景同时保留纹理槽安全余量。
- 组是变换记录加裁剪记录。组动效写在变换记录的 `motion` 字段。
- 着色器从 `uint` 解包记录。vulkan、d3d11 和 d3d12 使用 `src/shaders/` 的同一组 SPIR-V 文件，
  按功能保留着色器。CA 读取场景记录，使用图层属性或在分块上栅格化。
  CA 没有运行时 Vulkan 依赖。

### 玻璃着色器的来源

`src/shaders/glass.frag` 和 `desktop/glass.zig` 是第一方代码。液态玻璃的数值参数和行为描述来自 liquid-glass（https://github.com/bilalgursen/liquid-glass ，commit `476bd84c`，MIT，Copyright (c) 2026 Bilal Abdullah Guersen）。这个项目说明它的部分数值来自另外三个 MIT 项目：Glass HQ liquid-glass 0.0.2、Liquid Glass Studio（iyinchao）和 Glisse（0kzh）。zui 没有复制或翻译这些项目的代码。MIT 许可文本在 zui-kit 的 notices 中。

## 6. 构建和测试

在仓库根目录使用 `.zigversion` 里锁定的 Zig 版本。源码包只含消费模块需要的代码。带 Benchmark 的步骤从仓库运行。

| 步骤 | 范围 |
| --- | --- |
| `test` | 所选后端的单元测试和最小特性检查，无需窗口 |
| `test-contract` | 与 Vulkan 头文件无关的公共逻辑测试 |
| `test-replay` | 变化区、缓冲轮转、窗口、图像与时限规则 |
| `test-ca` | 模拟 CA 图层、栅格缓存和全绘结果，无 AppKit |
| `check-native` | 编译 macOS 的 x86_64、aarch64 Core Animation 目标 |
| `check-desktop` | 编译 vulkan、d3d11、d3d12 和 ca 的桌面目标，需要 Vulkan 头文件 |
| `check-windows`、`check-macos` | 编译 `src/` 的 Windows 和 macOS 目标 |
| `check` | 包含两个桌面编译检查和仓库行数检查，需要 Vulkan 头文件 |
| `check-package` | 在独立目录编译六种消费者配置 |
| `test-native`、`bench-native` | 使用与构建选项匹配的桌面宿主。运行时需要窗口环境 |

`check-ios`、`check-ios-simulator`、`check-android`、`check-android-x86_64` 只编译。
它们分别要求 `ZUI_IOS_LIBC`、`ZUI_IOS_SIMULATOR_LIBC`、`ZUI_ANDROID_LIBC` 和
`ZUI_ANDROID_X86_64_LIBC`，值为相应的 Zig libc 文件路径。缺少变量时步骤失败。
iOS 要配置 SDK 头库路径及 `darwin_sdk_dir`。Android 要配置 NDK 的公共和目标头文件目录、
`crt_dir` 与 `cc_dir`，默认 API 级别为 29。

### 6.1 原有单元测试项目

1. 实例和记录的大小与字段偏移。
2. 动效：cubic、spring、decay 曲线数值校验；替换动效时值和速度连续。
3. 路径：凹形、带洞、nonzero 与 even-odd 结果不同的用例。
4. 场景差异：只改一个项目时只有它的矩形进入 damage。
5. 组动效：上一帧和本帧的包围盒都进入 damage；结束后没有 damage。
6. 命中测试：动画中的组在新位置命中，在原位置不命中。
7. 命令生成：没有离屏层时，每个 damage 矩形只有一条绘制命令。
8. 帧抽取：矩形的像素逐行紧密排列；3 个帧都没有读取时，下一帧是整个画面；fence 没有完成时 `tapped` 用超时 0 并返回 null；帧按提交顺序返回。
9. 玻璃：没有效果组的场景不创建存储、缓冲区和管线；高玻璃和宽玻璃的存储各用自己的尺寸；超过上限时最大的玻璃按 `.none` 画；`.clamp` 玻璃不从旁边的 damage 重画；空闲时释放不用的存储。
10. 图片上限：当前重建的图片先上传；保留的图片等待没有 damage 的帧，其他图片删除；`exit` 期间图片层不给其他图片；没有上限时队列行为不变。
11. 图片渐隐：没有离屏层；CPU 上的着色器副本与离屏层的结果相差不超过 1/255；damage 只有图片自己的矩形；图片与相邻项目在同一条绘制命令中。
12. `HostHeap`：Vulkan 回调保持请求的对齐，重新分配保留内容，释放后计数回到原值。
