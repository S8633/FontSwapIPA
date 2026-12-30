# FontSwap 一键全局换字体（巨魔 IPA）

适用：iOS 16.4.1 + Dopamine 无根越狱 + TrollStore（巨魔）安装。
前提：已在 Dopamine 中绑定挂载 `/System/Library/Fonts`。
实际挂载路径在 `/private/preboot/<UUID>/dopamine-XXXXXX/procursus/mnt/System/Library/Fonts`，
App 会自动查找，不用手填。

## 原理

Dopamine 绑定挂载后，`/System/Library/Fonts` 可写。本 App 以 root helper
把字体包 zip 里的字体文件按目录规则覆盖进去，重启用户空间后全局生效。
不注入、不改密封卷，卸载挂载/恢复备份即可还原。

## 功能

- 粘贴蓝奏云链接，内嵌网页打开，输入网盘密码、点选字体包
- 拦截下载，自动保存 zip
- 一键应用：解压 -> 备份原字体 -> 按 Core/CoreAddition/CoreUI/LanguageSupport
  目录规则覆盖 -> 清键盘缓存 -> 重启用户空间
- 恢复原字体：从备份还原 -> 重启用户空间
- 也支持直接粘贴 zip 直链下载

## 字体包格式

zip 内按系统目录组织，例如：
```
Core/xxx.ttf
CoreAddition/AppleColorEmoji-160px.ttc
CoreUI/SFUI.ttf
LanguageSupport/PingFang.ttc
```
散文件（无目录）会按文件名匹配系统字体目录，匹配不到的跳过并在日志提示。

## 构建

无 Mac 时用 GitHub Actions 云编译（.github/workflows/build.yml），
产物 FontSwap.ipa 用巨魔安装。本地 Mac 用 Xcode 打开工程，
关闭签名，Scripts/build_ipa.sh 打包。

## 风险

- 覆盖前自动备份到 /var/mobile/Media/FontSwapBackup，别删。
- 字体包不完整可能导致部分文字回退/乱码，恢复原字体即可。
- 应用后必须重启用户空间才全局生效，普通注销不够。
