<div align="center">

[简体中文](./README.md) | **日本語** | [English](./README.en.md)

# zui

[![Release](https://img.shields.io/github/v/release/bintis/zui?include_prereleases&style=flat-square)](https://github.com/bintis/zui/releases/latest)
[![License: MIT](https://img.shields.io/github/license/bintis/zui?style=flat-square)](./LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1%2B-f7a41d?style=flat-square)](https://ziglang.org/)

Zig で書かれた、超高速かつ徹底的な低メモリ消費を追求する UI フレームワーク。

</div>

> [!WARNING]
> **実験的プロジェクト**：現在は初期開発段階にあり、API・アーキテクチャ・描画挙動は安定していません。予告なく破壊的変更が入る可能性があるため、本番環境での利用は推奨しません。

## 特徴

- **高速な GPU レンダリング**：シングルスレッド・ノンブロッキングな Vulkan インスタンス描画。リテインドシーン差分（scene diff）と部分ダーティ矩形（damage rect）再描画に対応。
- **低メモリ・低 VRAM 消費**：必要に応じて拡張されるテクスチャ配列チャンク、キャンバス間で共有可能な `Atlas`、ステージングバッファとオフスクリーンレイヤーの自動解放（`trim`）。
- **コア描画機能**：角丸矩形、グラデーション、ドロップシャドウ、FreeType によるベクターパスラスタライズ、グリフアトラス、オフスクリーンフェード／ブラーレイヤー、グループアニメーション（cubic / spring / decay）、ヒットテスト。
- **クロスプラットフォーム**：単一の Vulkan バックエンドで Linux（Wayland）、Windows、macOS（MoltenVK）に対応。

## 入手とクイックスタート

[GitHub Releases](https://github.com/bintis/zui/releases/latest) からソースパッケージ（`.tar.gz` / `.zip`）をダウンロードするか、`zig fetch` で依存関係に追加してください：

```sh
zig fetch --save https://github.com/bintis/zui/releases/download/<tag>/zui-<version>.tar.gz
```

動作要件：
- Zig `0.17.1+`
- Vulkan ヘッダ（必要に応じて環境変数 `RYN_VULKAN_INCLUDE` でパスを指定）
- FreeType（Linux ではシステムの `freetype` をリンク。Windows / macOS では `RYN_FREETYPE` で静的ライブラリディレクトリを指定可能）

ユニットテストの実行（GPU 不要）：

```sh
zig build test
```

インターフェース仕様の詳細は [SPEC.md](./SPEC.md) を参照してください。

## バージョン管理

バージョン番号は [build.zig.zon](./build.zig.zon) の `.version` で一元管理されています。`main` ブランチでバージョンを更新するか、対応する `v*` タグのプッシュまたは手動実行を行うと、GitHub Actions が自動的にソースパッケージを作成して Release を公開します。

## ライセンス

[MIT](./LICENSE)
