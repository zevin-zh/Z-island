<p align="center">
  <img src="DynamicIsland/Resources/Assets.xcassets/AppIcon.appiconset/icon1024.png" width="100" alt="Z-island">
</p>

<h1 align="center">Z-island</h1>

<p align="center">MacBook 刘海上的小工具。</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-0a84ff?logo=apple&logoColor=white">
  <img alt="Release" src="https://img.shields.io/github/v/release/zevin-zh/Z-island?label=release">
  <img alt="License" src="https://img.shields.io/badge/license-GPL--3.0-3da639">
</p>

<p align="center">
  <img src="docs/screenshots/shelf.png" width="72%" alt="暂存架">
</p>

## 这是什么

Z-island 是一个给 MacBook 刘海做的小工具。它平时收在菜单栏，鼠标移到刘海上时展开：文件和剪贴板可以随手放进去，亮度、键盘背光、大写锁定和 AirPods 状态也会显示在刘海两侧。

展开后的面板是 540×184。悬停时会先稍微撑开，再进入完整面板。没有刘海的屏幕也能用，可以调整外接显示器上的显示样式，或者让它只在鼠标靠近顶部时出现。

## 文件和剪贴板

把文件拖到刘海上就会放进暂存架。之后可以从这里拖出去，或者打开、快速查看、压缩、重命名、隔空投送。暂存内容在重启后也会保留。

剪贴板会记录文本、链接、图片和文件，点一下就能重新复制，也可以直接拖到其他 app。列表支持按类型筛选、搜索和置顶；普通历史默认保留 50 条，置顶项不占名额，数量可以在菜单栏里调整。

## 安装

1. 到 [Releases](https://github.com/zevin-zh/Z-island/releases) 下载最新的 `.dmg`，把 Z-island 拖进「应用程序」
2. 第一次打开如果被 Gatekeeper 拦住，在应用上右键，选择「打开」
3. 到菜单栏里的「Accessibility / 辅助功能」申请权限，再按提示去系统设置里开启

需要完全磁盘访问时，菜单里也有对应的申请入口。

系统要求是 macOS 15+。带刘海的 MacBook 体验最完整，外接显示器也可以使用。

## 许可

GPL-3.0。基于 [Atoll](https://github.com/Ebullioscopic/Atoll) 精简而来，版权与第三方许可见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)。
