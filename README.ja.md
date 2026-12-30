<div align="center">

[English](./README.md) | **日本語** | [简体中文](./README.zh-CN.md)

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.18.0--dev.2038%2Ba539e62dd-f7a41d?style=flat-square)](https://ziglang.org/)

Zig で書かれた、Blazing Fast かつ超低メモリ消費、240Hz アプリ構築のために設計された UI フレームワーク。

**バージョン `0.1.5` · 固定した Zig バージョン `0.18.0-dev.2038+a539e62dd`**

</div>

> [!WARNING]
> **実験的プロジェクト**：現在は初期開発段階にあり、API・アーキテクチャ・描画挙動は安定していません。予告なく破壊的変更が入る可能性があるため、本番環境での利用は推奨しません。

## 特徴

- **高速な GPU レンダリング**：シングルスレッド・ノンブロッキングな Vulkan インスタンス描画。リテインドシーン差分（scene diff）と部分ダーティ矩形（damage rect）再描画に対応。
- **低メモリ・低 VRAM 消費**：必要に応じて拡張されるテクスチャ配列チャンク、キャンバス間で共有可能な `Atlas`、ステージングバッファとオフスクリーンレイヤーの自動解放（`trim`）。
- **コア描画機能**：角丸矩形、グラデーション、ドロップシャドウ、FreeType によるベクターパスラスタライズ、グリフアトラス、オフスクリーンフェード／ブラーレイヤー、グループアニメーション（cubic / spring / decay）、ヒットテスト。
- **クロスプラットフォーム**：単一の Vulkan バックエンドで Linux（Wayland）、Windows、macOS（MoltenVK）に対応。
- **任意の 3D 機能（既定で無効）**：`world` は UI の下にプログラム独自の 3D シーンを描画できるようにし、`direct` は Windows に Direct3D 12 と Direct3D 11 を追加します。[任意の機能](#任意の機能)を参照してください。
- **レイヤードなエコシステム**：`zui` はシングルスレッド・ノンブロッキングな GPU 描画基盤に特化し、ネイティブウィンドウ・HarfBuzz 組版・Flex / 仮想リストレイアウト・ウィジェット・システムトレイ・ダイアログ・WebView・国際化・ターミナルキャンバスなどの上位ツールキットは [`zui-kit`](https://github.com/bintis/zui-kit) で提供。

## デスクトップ描画バックエンド（任意、実験的）

既定のビルドは `src/` だけをコンパイルします。新しいデスクトップ描画コードは `desktop/` にあり、ビルドオプションを明示したときだけコンパイルします。

| オプション | 対象 | 描画 |
| --- | --- | --- |
| `-Dbackend=auto`（既定） | すべて | `src/` の Vulkan |
| `-Dbackend=vulkan` | Linux、Windows、macOS | `desktop/` の Vulkan、増分更新 |
| `-Dbackend=d3d11` | Windows | `desktop/` の同じレンダラーを Direct3D 11 で実行 |
| `-Dbackend=d3d12` | Windows | `desktop/` の同じレンダラーを Direct3D 12 で実行 |
| `-Dbackend=ca` | macOS | Core Animation |

Direct3D 11 と 12 は `src/gpu/direct/` の 1 つの層を共有します。この層は Vulkan の呼び出しに Direct3D で応答します。既定の `src/` レンダラーは `zui_features.direct` で同じ層を使います。

使い方と制限は [MIGRATION.md](./MIGRATION.md)（中国語）を参照してください。

## ベンチマーク（`gui-bench`）

`app/3000` 全件構築（注文 3,000 行および複数行メッセージカード 3,000 件・合計 `33,228` プリミティブをプレースホルダー省略なしで構築）および `list/1M`（100 万行仮想リスト）において、`zui` の全コア操作は 240Hz の 1 フレーム予算（`4.16 ms`）以内に収まります：

| `app/3000` / `list/1M` 項目 | `zui` (`v0.1.1`) | 同一環境 `mygo 1.0`（倍率） | 公式非カリング 1 位（倍率） | カリング版 `nsh` / `nsh-rs`*（倍率） |
| :--- | :---: | :---: | :---: | :---: |
| `hover-nav` | **0.28 ms** | 0.75 ms (2.7×) | `zgui` 1.81 ms (6.5×) | `nsh-rs`* 1.44 ms (5.1×) |
| `hover-row` | **0.33 ms** | 0.77 ms (2.3×) | `zgui` 2.89 ms (8.8×) | `nsh-rs`* 1.52 ms (4.6×) |
| `click-menu` | **0.28 ms** | 1.01 ms (3.6×) | `tauri` 5.83 ms (20.8×) | `nsh-rs`* 2.61 ms (9.3×) |
| `click-compare` | **0.34 ms** | 0.99 ms (2.9×) | `tauri` 6.31 ms (18.5×) | `nsh-rs`* 2.76 ms (8.1×) |
| `key-type`（3,000 件メッセージ入力） | **0.28 ms** | 0.77 ms (2.7×) | `zgui` 2.63 ms (9.4×) | `nsh`* 6.53 ms (23.3×) |
| `key-search`（全表検索） | **1.58 ms** | 8.47 ms (5.4×) | `egui` 20.49 ms (13.0×) | `nsh`* 8.94 ms (5.7×) |
| `click-filter`（全表フィルタ） | **2.52 ms** | 4.46 ms (1.8×) | `egui` 25.86 ms (10.3×) | `nsh`* 9.78 ms (3.9×) |
| `click-sort`（3,000 行ソート） | **2.68 ms** | 4.74 ms (1.8×) | `zgui` 21.34 ms (8.0×) | `nsh`* 18.36 ms (6.8×) |
| `page-messages`（3,000 件メッセージ切替） | **3.33 ms** | 15.23 ms (4.6×) | `egui` 27.86 ms (8.4×) | `nsh`* 18.16 ms (5.5×) |
| `page-overview`（3,000 行概要切替） | **3.78 ms**（低負荷時 2.97 ms） | 14.17 ms (3.8–4.8×) | `egui` 32.01 ms (8.5–10.8×) | `nsh`* 17.12 ms (4.5–5.8×) |
| `list/1M` 100 万行ソート | **3.32 ms** | 73.82 ms (22.2×) | `egui` 11.37 ms (3.4×) | `nsh-rs` ~28 ms / `nsh` ~1100 ms |
| `list/1M` 行ホバー / メモリ | **0.29 ms / 37.7 MB** | 0.71 ms / 87.0 MB (2.4× / 2.3×) | `freya` 1.78 ms / 48.3 MB | `nsh-rs` 1.48 ms (5.1×) |
| コールド起動（`app/3000`） | **37.5 ms** | 170.2 ms (4.5×) | `tauri` 161.4 ms (4.3×) | `nsh`* 210.3 ms (5.6×) |
| アイドルメモリ（`app/3000` RSS） | **41.3 MB** | 117.4 MB (2.8×) | `iced` 128.8 MB (3.1×) | `nsh`* 97.3 MB (2.4×) |
| アイドル CPU（`app/3000`） | **0.018 ms/s** | 0.32 ms/s (18×) | `flutter` 0.09 ms/s (5×) | `nsh-rs`* 0.23 ms/s (13×) |
| スクロール CPU（144Hz 満フレーム・ドロップ 0） | **25.7 ms/s** | 129.7 ms/s (5.0×) | `zgui` 82 ms/s (3.2×) | `nsh-rs`* 75 ms/s (2.9×, 2 フレ欠落) |
| 最小バイナリサイズ | **0.41 MiB** | 10.38 MiB (25×) | `qt` 1.63 MiB / `zgui` 368 MiB (4×–900×) | `nsh-rs` 51.9 MiB (126×) |

**`v0.1.5` を固定した Zig でビルドした 240 Hz ゲート**：最も遅いコア操作は `page-messages` で、中央値は **3.42 ms**（`app/3000`、4 回）。`list/1M` のソートの中央値は **3.31 ms**（5 回）。アイドル時のメモリは **41.9 MB**。同じ回での、リリース前の `main` は 3.56 ms、3.44 ms、43.9 MB。

**データ出典および計測条件**：
- **ベンチマークスイートとソースコード**：[`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench)（[`zortax/gui-bench`](https://github.com/zortax/gui-bench) フォーク）のヘッドレス Wayland コンポジタ（`fakeland`、`1280×800`）を使用。操作レイテンシは `gui-bench` 標準定義の `input_to_commit_p50 + commit_to_ready_p50`（入力から GPU 描画完了までの中央値、VBlank 待ちを除く）です。`zui` のベンチマーク実装は [`./Benchmark`](./Benchmark) に収録しています。
- **同一マシン実測（`zui v0.1.1` と `mygo`）**：同一の Linux x86_64 環境（AMD Ryzen 7 8700G / Radeon 780M Graphics、Wayland `fakeland` @ 144Hz & 240Hz）上で、[`egoist/mygo`](https://github.com/egoist/mygo) `v1.0.0-beta.4`（GTK4 + Vulkan）と直接比較計測しました。
- **公式リーダーボードデータおよび `*` 注記**：「公式非カリング 1 位」（全量ツリー構築 18 フレームワークの各項目最速値）および「カリング版 `nsh` / `nsh-rs`*」（`v0.8.1`）は、[`huacnlee.github.io/gui-bench`](https://huacnlee.github.io/gui-bench/) 公開データセット（`data/2026-12-04-linux-x64`、24 コア Intel Core Ultra 7 270K Plus、Linux x86_64 @ 144Hz）より引用しています（ハードウェアが異なるため異環境比較は参考値とし、同一環境の直接比較は `mygo` 列をご参照ください）。`*` 注記：`nsh` / `nsh-rs` は `app/3000` のスクロール領域で画面外の子要素をデフォルトでカリング（約 32 行の実ノード＋2,968 プレースホルダー）するため、公式 `app` 全量ランキングでは別枠表記となっています。

## 入手とクイックスタート

[GitHub Releases](https://github.com/bintis/zui/releases/latest) からソースパッケージ（`.tar.gz` / `.zip`）をダウンロードするか、`zig fetch` で依存関係に追加してください：

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/v0.1.5/zui-0.1.5.tar.gz
```

動作要件：
- Zig `0.18.0-dev.2038+a539e62dd`。各リリースはこの固定バージョンでビルドしてテストします。ビルドできる最も古いバージョンは `0.18.0-dev.1452+1261d08ff` です。
- 新しい Zig での初回ビルドにはネットワークが必要です。新しい Zig には C トランスレーターが内蔵されていないため、ビルドは公式パッケージ [`translate_c`](https://codeberg.org/ziglang/translate-c) を取得します。固定バージョンは、パッケージがキャッシュにあってもサーバーに接続します。サーバーが接続を拒否した場合は、ビルドをもう一度実行してください。
- Vulkan ヘッダ（必要に応じて環境変数 `ZUI_VULKAN_INCLUDE` でパスを指定）
- FreeType（Linux ではシステムの `freetype` をリンク。Windows / macOS では `ZUI_FREETYPE` で静的ライブラリディレクトリを指定可能）

ユニットテストの実行（GPU 不要）：

```sh
zig build test
```

インターフェース仕様の詳細は [SPEC.md](./SPEC.md) を参照してください。

### 任意の機能

2 つの機能は既定で無効です。有効にしないプログラムには、そのコードは含まれません。プログラムのルートソースファイルで有効にします。

```zig
pub const zui_features: zui.Features = .{ .world = true, .direct = true };
```

- `world`：UI の下の 3D シーン（`Canvas.showWorld`、`Canvas.vulkan`）。
- `direct`：Windows の Direct3D 12 と Direct3D 11。`world` は不要です。Windows 向けでは、`b.dependency("zui", ...)` にオプション `.direct = true` も渡します。`src/root.zig` を直接追加するプログラムは、代わりに `src/gpu/direct/direct.h` から翻訳した `direct` という名前のインポートを渡します。

## 関連プロジェクト

- [**`zui-kit`**](https://github.com/bintis/zui-kit)：`zui` の上に構築された MIT ライセンスのクロスプラットフォーム再利用可能 Zig UI コンポーネント＆アプリケーションツールキット。Wayland / Win32 / AppKit ウィンドウと背景ブラー、HarfBuzz + FreeType 組版、Unicode 17.0.0、Flex / Grid / 仮想リストレイアウトと FLIP モーション、標準ウィジェット＆拡張ビュー（ガラス表現、リッチテキスト、Markdown、チャート、コード / Diff、ターミナル）、システムトレイ、ファイルダイアログ、デスクトップ背景レイヤー（`backdrop`）、ネイティブ WebView、純 Zig D-Bus、CLDR / ICU4X 国際化、Linux ターミナルキャンバス（`tui`）を提供。

## バージョン管理

バージョン番号は [build.zig.zon](./build.zig.zon) の `.version` で一元管理されています。`main` ブランチでバージョンを更新するか、対応する `v*` タグのプッシュまたは手動実行を行うと、GitHub Actions が自動的にソースパッケージを作成して Release を公開します。

[.zigversion](./.zigversion) に固定した Zig バージョンを記録しています。いずれかの README にプロジェクトのバージョンと固定した Zig バージョンの両方が書かれていない場合、Release ワークフローは停止します。

## コントリビューション

コントリビューションを心より歓迎します！`zui` の 240Hz 描画性能・省メモリ性・設計の明快さを維持するため、Pull Request を送る際は以下の点にご協力をお願いします：

- **まずは Issue で相談（AI 支援コードも歓迎）**：AI 支援・AI 生成コードを一律に拒否することはありません。生産性を高めるツールの活用は歓迎しますが、描画 API や内部設計が急速に変化しているため、大きな機能追加や改修の前に、**まず Issue を立てて設計方針やスコープを相談**していただけるとスムーズです（提出コードの理解・検証・品質には投稿者ご自身が責任を持ってください）。
- **エレガントで再利用可能なコード**：シングルスレッド・ノンブロッキングなホットパスにふさわしい、簡潔で再利用性の高い Zig コードを心がけてください。既存のプリミティブやデータ構造を活かし、重複ヘルパーや場当たり的な回避策の追加は避けてください。
- **`zig build test` と Zig Lint（`zig build check`）の通過**：PR 作成前にローカルで `zig build test` および `zig build check`（Windows / macOS クロスコンパイル検証、2 行の MIT SPDX ヘッダ、`.zig` 1 行 100 コードポイント以下・1 ファイル 2000 行以下、インラインコメント禁止、コードサイズ規律）が通ることを確認してください。
- **`desktop/` を変更する場合**：`zig build test-desktop test-contract test-replay test-ca check-package` も実行してください。
- **本体での 240Hz ゲートおよび Lint 検証**：極小のメモリ／VRAM 消費で全コア操作を 240Hz の 1 フレーム予算（`<= 4.16 ms`）に収めることは必須要件です。マージにあたっては Zig lint に加え、[`./Benchmark`](./Benchmark)（`gui-bench`）および上流ホストアプリケーション本体での **240Hz パフォーマンス＆受け入れゲート**を通過する必要があります。

## ライセンス

- `zui` コアライブラリおよびソースリリースパッケージ：[MIT](./LICENSE)。
- [`./Benchmark`](./Benchmark) ベンチマークプログラム：ファーストパーティの `zui` Wayland/Vulkan ハーネスコードは [MIT](./LICENSE)。ベンチマーク仕様および決定論的データセット（`Benchmark/src/spec.zig`）は [`zortax/gui-bench`](https://github.com/zortax/gui-bench) / [`huacnlee/gui-bench`](https://github.com/huacnlee/gui-bench) の `apps/shared/dashboard.rs` および `cli.rs` から移植されており、[Apache-2.0](./Benchmark/LICENSE-APACHE) に従います（詳細は [Benchmark/NOTICE](./Benchmark/NOTICE) および [Benchmark/README.md](./Benchmark/README.md) を参照）。
